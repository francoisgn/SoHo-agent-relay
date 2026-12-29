#!/usr/bin/env bash
# Déploie claude-relay sur l'hôte Docker (RELAY_SSH_HOST) :
#   0. before anything changes on the host: pull the image built by CI (RELAY_REGISTRY_IMAGE set; by digest, attestation
#      checked), and download the Claude Code binary pinned in claude-code.env from Anthropic (SHA-256 checked);
#   1. copie Dockerfile, compose, bin/, policy/, local/ et .env dans $RELAY_DATA/app
#      (tar via ssh : pas de scp/SFTP sur DSM) ;
#   2. image claude-relay:local : celle de la CI, ou (RELAY_REGISTRY_IMAGE vide) build sur l'hôte ; the image it replaces
#      stays as claude-relay:previous (rollback) ;
#   3. prépare les volumes (home, workspace, logs, secrets) avec l'uid du conteneur, the binary owned by root ;
#   4. `up -d` ciblé sur le seul service claude-relay (aucun autre conteneur touché).
# Usage : scripts/deploy.sh [--no-up]
set -euo pipefail

# shellcheck source=/dev/null  # common.sh, à côté de ce script
. "$(dirname "$0")/common.sh"
load_env

do_up=1
[ "${1:-}" = "--no-up" ] && do_up=0

cd "$RELAY_DIR"

# Fichiers personnels : à défaut, partir des exemples (avec avertissement).
if [ ! -f local/CLAUDE.md ]; then
  cp local/CLAUDE.md.example local/CLAUDE.md
  warn "local/CLAUDE.md missing: created from the example, edit it"
fi
mkdir -p local/managed-settings.d
if ! compgen -G 'local/managed-settings.d/*.json' >/dev/null; then
  cp local/managed-settings.d/50-local.json.example local/managed-settings.d/50-local.json
  warn "local/managed-settings.d is empty: created 50-local.json from the example"
fi
for f in policy/managed-settings.json policy/remote-control-settings.json local/managed-settings.d/*.json; do
  jq empty "$f" 2>/dev/null || die "invalid JSON: $f"
done
ok "local config present and valid"

# shellcheck source=/dev/null  # versioned pin, next to the Dockerfile
. ./claude-code.env
[[ ${CLAUDE_CODE_VERSION:-} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && ${CLAUDE_CODE_SHA256:-} =~ ^[0-9a-f]{64}$ ]] ||
  die "claude-code.env: invalid version or SHA-256 (scripts/pin-claude-code.sh <version>)"

# 0. Image built by CI. Its tag is a hash of Dockerfile + bin/ (image-tag.sh): the image always matches the files
#    of this checkout. The tag is resolved to a digest here, the attestation is checked on that digest, and the host
#    pulls that digest. Public package: no token anywhere.
registry_digest() { # <image> <tag> : digest of the manifest, read without credentials
  local host=${1%%/*} name=${1#*/} token
  token=$(curl -fsSL --retry 3 "https://$host/token?service=$host&scope=repository:$name:pull" | jq -r '.token // empty') ||
    return 1
  curl -fsSL --retry 3 -o /dev/null -D - -H "Authorization: Bearer $token" \
    -H 'Accept: application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
    "https://$host/v2/$name/manifests/$2" |
    tr -d '\r' | awk 'tolower($1) == "docker-content-digest:" { print $2 }'
}
pull_image() {
  remote "$RELAY_DOCKER" "$1" <<'EOF'
set -euo pipefail
# shellcheck disable=SC2086
$1 pull -q "$2"
EOF
}
image_ref=""
if [ -n "$RELAY_REGISTRY_IMAGE" ]; then
  [ "${RELAY_INSTALL_BUN:-false}/$RELAY_UID/$RELAY_GID" = "false/1500/1500" ] ||
    die "the CI image has no Bun and uses uid/gid 1500: empty RELAY_REGISTRY_IMAGE in .env to build on the host"
  [ -n "${RELAY_REGISTRY_REPO:-}" ] || die "RELAY_REGISTRY_REPO not set in .env (<owner>/<repository> that builds the image)"
  command -v gh >/dev/null || die "gh not found (needed to check the image attestation)"
  [ -z "$(git status --porcelain -- Dockerfile bin)" ] ||
    die "uncommitted changes in Dockerfile or bin/: commit and merge them, or empty RELAY_REGISTRY_IMAGE to build on the host"
  image_tag=$(scripts/image-tag.sh)
  image_digest=$(registry_digest "$RELAY_REGISTRY_IMAGE" "$image_tag") || image_digest=""
  [[ $image_digest =~ ^sha256:[0-9a-f]{64}$ ]] ||
    die "$RELAY_REGISTRY_IMAGE:$image_tag not found: is the workflow 'image' green on main, and the package public?"
  image_ref="$RELAY_REGISTRY_IMAGE@$image_digest"
  gh attestation verify "oci://$image_ref" --repo "$RELAY_REGISTRY_REPO" --source-ref refs/heads/main \
    --signer-workflow "$RELAY_REGISTRY_REPO/.github/workflows/image.yml" >/dev/null ||
    die "no valid attestation for $image_ref: not deployed"
  ok "image $image_tag built by $RELAY_REGISTRY_REPO (attestation verified)"
  spin "Pulling $image_ref on $RELAY_SSH_HOST" pull_image "$image_ref" || die "pull failed: nothing was changed"
fi

fetch_claude() {
  remote "$RELAY_DATA/claude-code" "$CLAUDE_CODE_VERSION" "$CLAUDE_CODE_SHA256" <scripts/fetch-claude-code.sh
}
spin "Claude Code $CLAUDE_CODE_VERSION on $RELAY_SSH_HOST" fetch_claude ||
  die "Claude Code $CLAUDE_CODE_VERSION not installed: the running relay is unchanged"

# 1. Copie : archive tar poussée via ssh (COPYFILE_DISABLE : pas de fichiers ._* macOS),
#    extraite dans app.new puis basculée, pour ne jamais laisser de fichiers obsolètes.
copy_files() {
  local q
  q=$(printf %q "$RELAY_DATA")
  # shellcheck disable=SC2029  # expansion côté client voulue (chemin quoté)
  ssh "$RELAY_SSH_HOST" "mkdir -p $q && cat > $q/.app.tar" < <(
    COPYFILE_DISABLE=1 tar -c --exclude '*.example' \
      Dockerfile .dockerignore docker-compose.yml .env bin policy local
  )
  remote "$RELAY_DATA" "$CLAUDE_CODE_VERSION" <<'EOF'
set -euo pipefail
data=$1
rm -rf "$data/app.new"
mkdir -p "$data/app.new"
tar -x -C "$data/app.new" -f "$data/.app.tar"
rm -f "$data/.app.tar"
chmod 600 "$data/app.new/.env"
# Read by docker-compose: which version directory is mounted on /opt/claude-code
printf '\nCLAUDE_CODE_VERSION=%s\n' "$2" >>"$data/app.new/.env"
# Point de montage des réglages locaux dans policy/ (monté en lecture seule)
mkdir -p "$data/app.new/policy/managed-settings.d"
# L'ancien app/ reste monté par le conteneur en cours : on le garde de côté (horodaté)
# et on le supprime après le redémarrage (étape 4).
if [ -d "$data/app" ]; then mv "$data/app" "$data/app.old.$(date +%s)"; fi
mv "$data/app.new" "$data/app"
echo "files in $data/app"
EOF
}
spin "Copying files to $RELAY_SSH_HOST:$RELAY_DATA/app" copy_files

# 2. The new image (pulled, or built on the host as claude-relay:next) becomes claude-relay:local; the one it replaces
#    stays as claude-relay:previous. Same image: neither tag moves, so the rollback image is kept.
switch_image() { # <image ref>
  remote "$RELAY_DOCKER" "$1" <<'EOF'
set -euo pipefail
docker=$1 ref=$2
# shellcheck disable=SC2086
id() { $docker image inspect -f '{{.Id}}' "$1" 2>/dev/null || true; }
old=$(id claude-relay:local)
[ "$(id "$ref")" != "$old" ] || { echo "image unchanged"; exit 0; }
# shellcheck disable=SC2086
[ -z "$old" ] || $docker tag claude-relay:local claude-relay:previous
# shellcheck disable=SC2086
$docker tag "$ref" claude-relay:local
EOF
}

# Build sur l'hôte avec `docker build` (docker-compose v1 sous sudo délègue le build à
#    un `docker` absent du PATH sécurisé de sudo sur DSM). CPU modeste : plusieurs minutes.
build() {
  remote "$RELAY_DATA" "$RELAY_DOCKER" "${RELAY_INSTALL_BUN:-false}" "$RELAY_UID" "$RELAY_GID" <<'EOF'
set -euo pipefail
cd "$1/app"
# shellcheck disable=SC2086
$2 build -t claude-relay:next \
  --build-arg INSTALL_BUN="$3" --build-arg RELAY_UID="$4" --build-arg RELAY_GID="$5" .
EOF
}
if [ -z "$RELAY_REGISTRY_IMAGE" ]; then
  spin "Building the image on $RELAY_SSH_HOST" build
  image_ref=claude-relay:next
fi
spin "Switching claude-relay:local to the new image" switch_image "$image_ref"

# 3. Volumes : créés puis attribués à l'uid du conteneur via un conteneur jetable
#    (pas de sudo chown hors docker sur DSM). ~/.claude pré-créé, sinon Docker le créerait
#    en root pour y monter CLAUDE.md.
prepare_volumes() {
  remote "$RELAY_DATA" "$RELAY_DOCKER" "$RELAY_UID" "$RELAY_GID" "$CLAUDE_CODE_VERSION" <<'EOF'
set -euo pipefail
data=$1 docker=$2 uid=$3 gid=$4 version=$5
mkdir -p "$data/home" "$data/workspace" "$data/logs" "$data/secrets"
# shellcheck disable=SC2086
$docker run --rm --network none --user 0 --entrypoint sh \
  -v "$data:/d" claude-relay:local -c "
    set -e
    mkdir -p /d/home/.claude
    chown $uid:$gid /d/home /d/home/.claude /d/workspace /d/logs /d/secrets
    # chmod retire aussi les ACL Synology héritées (sinon lisibles par tous)
    chmod 700 /d/home /d/home/.claude /d/workspace /d/logs /d/secrets
    # Claude Code: root-owned
    chown -R root:root /d/claude-code/$version
    chmod -R u=rwX,go=rX /d/claude-code/$version
    for f in /d/secrets/*; do [ -f \"\$f\" ] || continue; chown $uid:$gid \"\$f\"; chmod 600 \"\$f\"; done
  "
echo "owner $uid:$gid"
EOF
}
spin "Preparing volumes" prepare_volumes

# 4. Démarrage ciblé
if [ "$do_up" -eq 1 ]; then
  up() {
    remote "$RELAY_DATA" "$RELAY_COMPOSE" "$RELAY_DOCKER" "$CLAUDE_CODE_VERSION" <<'EOF'
set -euo pipefail
cd "$1/app"
# --force-recreate : app/ est remplacé à chaque déploiement, les montages policy/ et local/
# doivent pointer sur le nouveau dossier (Claude reprend ses sessions au redémarrage).
# shellcheck disable=SC2086
$2 -p claude-relay up -d --no-deps --force-recreate claude-relay
# Anciennes versions de app/ (plus montées) : ménage, sans échouer si l'une résiste.
rm -rf "$1"/app.old* 2>/dev/null || echo "warn: some $1/app.old* could not be removed" >&2
# Claude Code: only now that the new container runs (the old one used its own version until here). The version in use
# and the 2 newest others stay, for a rollback without a download. Root-owned, hence the throwaway container.
# shellcheck disable=SC2086
$3 run --rm --network none --user 0 --entrypoint sh -v "$1/claude-code:/c" claude-relay:local -c \
  "ls -1t /c | grep -vxF '$4' | tail -n +3 | while read -r v; do rm -rf \"/c/\$v\"; done" ||
  echo "warn: old Claude Code versions not removed" >&2
EOF
  }
  spin "Starting container claude-relay (this service only)" up
  info "status: ssh $RELAY_SSH_HOST '$RELAY_DOCKER ps --filter name=claude-relay'"
  info "first run: ssh -t $RELAY_SSH_HOST '$RELAY_DOCKER exec -it claude-relay claude auth login'"
else
  warn "--no-up: container not (re)started"
fi
