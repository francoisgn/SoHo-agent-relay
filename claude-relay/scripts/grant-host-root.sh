#!/usr/bin/env bash
# Gives the relay root on its host, one confirmed command at a time (opt-in, after grant-host-ssh.sh):
#   1. host/relay-root is installed as /usr/local/bin/relay-root (root:root 0755);
#   2. /etc/sudoers.d/claude-relay lets the relay's host account run that file only, without a password;
#   3. guard-bash (already in the policy) asks the operator on the phone before every relay-root call.
# The host may have no visudo (Synology DSM) and a broken sudoers file breaks every sudo, `sudo docker` included.
# So the files are written by a root container that removes the sudoers file again unless the host proves, within
# 60 s, that sudo still works (dead man's switch). The container uses the relay image already on the host.
# Idempotent. Undo: scripts/grant-host-root.sh --revoke.
# Run it from the operator's workstation (Mac), never from the relay.
# shellcheck disable=SC2029  # remote commands are built on the client side, on purpose
set -euo pipefail

# shellcheck source=/dev/null  # common.sh, next to this script
. "$(dirname "$0")/common.sh"
load_env

RELAY_HOST_USER=${RELAY_HOST_USER:-$(ssh "$RELAY_SSH_HOST" 'id -un')}
[[ $RELAY_HOST_USER =~ ^[a-z_][a-z0-9_.-]*$ ]] || die "RELAY_HOST_USER: unexpected name '$RELAY_HOST_USER'"
RELAY_IMAGE=${RELAY_IMAGE:-claude-relay:local}
WRAPPER="$RELAY_DIR/host/relay-root"
SUDOERS_LINE="$RELAY_HOST_USER ALL=(root) NOPASSWD: /usr/local/bin/relay-root"

# Root shell in a throwaway container: host /usr/local/bin and /etc/sudoers.d mounted, no network.
# $1: host directory mounted read-only as /in; $2: the sh -c script. No stdin: Docker 20.10 hangs on
# `docker run -i` fed by ssh (see set-secret.sh).
root_sh() {
  ssh "$RELAY_SSH_HOST" "$RELAY_DOCKER run --rm --network none --user 0 --entrypoint sh \
    -v /usr/local/bin:/h/bin -v /etc/sudoers.d:/h/sudoers.d -v $1:/in:ro $RELAY_IMAGE -c $(printf %q "$2")"
}

if [ "${1:-}" = "--revoke" ]; then
  # shellcheck disable=SC2329  # called through spin
  revoke() {
    # Removing files cannot break sudo: no dead man's switch needed.
    root_sh /usr/local/bin 'rm -f /h/sudoers.d/claude-relay /h/bin/relay-root'
  }
  spin "Removing /etc/sudoers.d/claude-relay and /usr/local/bin/relay-root" revoke
  ok "revoked (relay-root calls now fail; guard-bash keeps asking for them)"
  exit 0
fi

[ -r "$WRAPPER" ] || die "missing $WRAPPER"
ssh "$RELAY_SSH_HOST" "$RELAY_DOCKER image inspect $RELAY_IMAGE >/dev/null" ||
  die "image $RELAY_IMAGE not found on $RELAY_SSH_HOST (deploy the relay first, or set RELAY_IMAGE)"

# Staging directory in the host account's home: the wrapper, then the "sudo still works" flag.
stage=$(ssh "$RELAY_SSH_HOST" 'umask 077; mktemp -d "$HOME/.agent-relay-root.XXXXXX"')
case "$stage" in /*/.agent-relay-root.*) ;; *) die "unexpected staging directory '$stage'" ;; esac
trap 'ssh "$RELAY_SSH_HOST" "rm -rf $stage" || warn "left $stage on the host"' EXIT
stage_file() { ssh "$RELAY_SSH_HOST" "cat > $stage/$1"; }
stage_wrapper() { stage_file relay-root <"$WRAPPER"; }
spin "Staging the wrapper on $RELAY_SSH_HOST" stage_wrapper

# The container: install, then wait for /in/sudo-ok; without it after 60 s, remove the sudoers file again.
# Names with a dot are ignored by sudo: the file is written as .claude-relay.tmp, then renamed in one step.
install_script="set -eu
install -m 0755 -o 0 -g 0 /in/relay-root /h/bin/relay-root
printf '%s\n' '$SUDOERS_LINE' > /h/sudoers.d/.claude-relay.tmp
chown 0:0 /h/sudoers.d/.claude-relay.tmp && chmod 0440 /h/sudoers.d/.claude-relay.tmp
mv -f /h/sudoers.d/.claude-relay.tmp /h/sudoers.d/claude-relay
echo installed
i=0
while [ \$i -lt 60 ]; do [ -f /in/sudo-ok ] && { echo confirmed; exit 0; }; sleep 1; i=\$((i + 1)); done
rm -f /h/sudoers.d/claude-relay
echo 'rolled back: sudo was not confirmed within 60 s' >&2
exit 3"

printf '%s\n' "$install_script" | stage_file install.sh
log=$(mktemp)
root_sh "$stage" 'sh /in/install.sh' >"$log" 2>&1 &
pid=$!

# Docker 20.10 may hold the container's output until it exits: the probe does not wait for "installed", it
# retries sudo (refused, harmlessly, until the sudoers file is in place) and drops the flag once it works.
probe() {
  ssh "$RELAY_SSH_HOST" "n=0; until sudo -n /usr/local/bin/relay-root /usr/bin/id -u 2>/dev/null | grep -qx 0; do
      n=\$((n + 1)); [ \$n -le 45 ] || exit 1; sleep 1
    done; $RELAY_DOCKER version >/dev/null && touch $stage/sudo-ok"
}
if spin "Installing, then checking that sudo (relay-root and docker) still works" probe && wait "$pid"; then
  rm -f "$log"
  ok "relay can run root commands on its host: ssh docker-host 'sudo -n /usr/local/bin/relay-root <cmd>' (asked on the phone each time)"
else
  wait "$pid" || true
  ko "install failed or not confirmed; container output:"
  cat "$log" >&2
  rm -f "$log"
  exit 1
fi
