#!/usr/bin/env bash
# deploy.sh image modes (pull the CI image or build on the host) and the Claude Code download, with ssh, docker, curl
# and gh replaced by stubs: no network, no Docker.
# shellcheck disable=SC2329,SC2119,SC2120  # helpers called through t()
set -euo pipefail

src=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# A git hook exports GIT_DIR and friends: they would point the fixture's git at the real repository.
unset "${!GIT_@}"
export DOTFILES=/nonexistent NO_COLOR=1 CALLS="$tmp/calls" TMPDIR="$tmp/t"
app="$tmp/repo/claude-relay"
mkdir -p "$tmp/stub" "$TMPDIR" "$app"
cp -R "$src/Dockerfile" "$src/.dockerignore" "$src/docker-compose.yml" "$src/bin" "$src/policy" "$src/scripts" "$app/"
mkdir -p "$app/local/managed-settings.d"
echo x >"$app/local/CLAUDE.md"
echo '{}' >"$app/local/managed-settings.d/50-local.json"

cat >"$tmp/stub/ssh" <<'S'
#!/usr/bin/env bash
shift; echo "ssh $*" >>"$CALLS"; exec bash -c "$*"
S
cat >"$tmp/stub/docker" <<'S'
#!/usr/bin/env bash
echo "docker $*" >>"$CALLS"
case " $* " in
  *" image inspect "*" claude-relay:local "*) echo sha256:old ;;
  *" image inspect "*) echo "${PULLED_ID:-sha256:new}" ;;
  *" pull "*) [ -z "${FAIL_PULL:-}" ] ;;
esac
S
digest=sha256:$(printf 'a%.0s' {1..64})
export DIGEST=$digest
cat >"$tmp/stub/curl" <<'S'
#!/usr/bin/env bash
echo "curl $*" >>"$CALLS"
out='' prev=''
for a in "$@"; do [ "$prev" = -o ] && out=$a; prev=$a; done
case "$*" in
  */token\?*) echo '{"token":"anonymous"}' ;;
  */manifests/*) [ -z "${NO_IMAGE:-}" ] || exit 22; printf 'HTTP/2 200\r\nDocker-Content-Digest: %s\r\n\r\n' "$DIGEST" ;;
  *downloads.claude.ai*) printf %s "${BINARY:-fake claude}" >"$out" ;;
  *) exit 22 ;;
esac
S
cat >"$tmp/stub/gh" <<'S'
#!/usr/bin/env bash
echo "gh $*" >>"$CALLS"; [ -z "${BAD_ATTESTATION:-}" ]
S
# macOS before sha256sum was included: same output from shasum
command -v sha256sum >/dev/null || printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' >"$tmp/stub/sha256sum"
chmod +x "$tmp"/stub/*
export PATH="$tmp/stub:$PATH"

pin() { printf 'CLAUDE_CODE_VERSION=%s\nCLAUDE_CODE_SHA256=%s\n' "$1" "$(printf 'fake claude' | sha256sum | cut -d' ' -f1)" >"$app/claude-code.env"; }
pin 1.2.3
g() { git -C "$tmp/repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
g init -q --template=
g add -A
g commit -qm fixture

env_file() { printf 'RELAY_SSH_HOST=h\nRELAY_DATA=%s\nRELAY_COMPOSE=true\nRELAY_REGISTRY_IMAGE=%s\nRELAY_REGISTRY_REPO=owner/repo\n%s' "$tmp/data" "$1" "${2:-}" >"$app/.env"; }
rerun() { : >"$CALLS"; "$app/scripts/deploy.sh" ${1:+"$1"} >"$tmp/out" 2>&1; }
run() { rm -rf "$tmp/data"; rerun; }
failed=0
t() { local label=$1; shift; if "$@"; then echo "ok      $label"; else echo "ko      $label"; sed 's/^/        /' "$tmp/out"; failed=1; fi; }
called() { grep -qF -- "$1" "$CALLS"; }
not() { ! "$@"; }
no_app() { [ ! -e "$tmp/data/app" ] && not called "docker tag"; }

img=ghcr.io/owner/claude-relay
tag=$("$app/scripts/image-tag.sh")
env_file "$img"
t "registry: deploy succeeds" run
t "registry: resolves the content tag" called "/v2/owner/claude-relay/manifests/$tag"
t "registry: attestation checked on the digest" called "gh attestation verify oci://$img@$digest --repo owner/repo"
t "registry: attestation limited to main" called "--source-ref refs/heads/main"
t "registry: attestation limited to the workflow" called "--signer-workflow owner/repo/.github/workflows/image.yml"
t "registry: pulls by digest" called "pull -q $img@$digest"
t "registry: keeps the previous image" called "docker tag claude-relay:local claude-relay:previous"
t "registry: tags the new one claude-relay:local" called "docker tag $img@$digest claude-relay:local"
t "registry: no build on the host" not called "docker build"
t "registry: files deployed" test -f "$tmp/data/app/.dockerignore"
t "claude: installed in its version directory" test -x "$tmp/data/claude-code/1.2.3/claude"
t "claude: version passed to compose" grep -qx CLAUDE_CODE_VERSION=1.2.3 "$tmp/data/app/.env"
t "claude: last .env line intact" grep -qx RELAY_REGISTRY_REPO=owner/repo "$tmp/data/app/.env"
t "claude: no temporary directory left" test "$(ls -A "$tmp/data/claude-code")" = 1.2.3
t "second deploy succeeds" rerun
t "old versions pruned after the start" called "$tmp/data/claude-code:/c"
t "--no-up: deploy succeeds" rerun --no-up
t "--no-up: no version pruned (the running relay may use it)" not called "$tmp/data/claude-code:/c"
t "second deploy: binary not downloaded again" not called downloads.claude.ai
echo tampered >"$tmp/data/claude-code/1.2.3/claude"
t "altered binary on the host: refused" not rerun
export PULLED_ID=sha256:old
t "same image: deploy succeeds" run
t "same image: previous one not overwritten" not called "docker tag"
unset PULLED_ID
export BINARY=other
t "wrong checksum: deploy fails" not run
t "wrong checksum: nothing installed" test -z "$(ls -A "$tmp/data/claude-code")"
t "wrong checksum: app and image untouched" no_app
unset BINARY
export FAIL_PULL=1
t "failed pull: deploy fails" not run
t "failed pull: host untouched" test ! -e "$tmp/data"
unset FAIL_PULL
export BAD_ATTESTATION=1
t "bad attestation: deploy fails" not run
t "bad attestation: nothing sent to the host" not called "ssh "
unset BAD_ATTESTATION
export NO_IMAGE=1
t "image not published: deploy fails" not run
t "image not published: nothing sent to the host" not called "ssh "
unset NO_IMAGE
echo '# edit' >>"$app/bin/unifi"
t "uncommitted bin/: refused" not run
t "uncommitted bin/: nothing sent" test ! -s "$CALLS"
g commit -qam edit
t "tag changes with bin/" test "$("$app/scripts/image-tag.sh")" != "$tag"
env_file "$img" RELAY_INSTALL_BUN=true
t "Bun with the CI image: refused" not run
env_file ""
t "no RELAY_REGISTRY_IMAGE: deploy succeeds" run
t "no RELAY_REGISTRY_IMAGE: keeps the previous image" called "docker tag claude-relay:local claude-relay:previous"
t "no RELAY_REGISTRY_IMAGE: builds on the host" called "docker build -t claude-relay:next"
export PULLED_ID=sha256:old
t "host build, same image: deploy succeeds" run
t "host build, same image: previous one not overwritten" not called "docker tag"
unset PULLED_ID
t "no RELAY_REGISTRY_IMAGE: no pull" not called " pull "
exit "$failed"
