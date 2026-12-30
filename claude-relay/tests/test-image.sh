#!/usr/bin/env bash
# Smoke test of a built image: it does not contain Claude Code, and every tool starts as the relay user, on a
# read-only rootfs, without network. With a directory holding the pinned binary, mounted as in docker-compose.yml:
# Claude Code starts and cannot be written.
# Usage: tests/test-image.sh <image> [directory with claude]
set -euo pipefail

image=${1:?usage: test-image.sh <image> [directory with claude]}
claude_dir=${2:-}
root=$(cd "$(dirname "$0")/.." && pwd)
arg() { sed -n "s/^ARG $1=//p" "$root/Dockerfile"; }
claude_version=$(sed -n 's/^CLAUDE_CODE_VERSION=//p' "$root/claude-code.env")

# As root, over the whole image: no Claude Code package, no file of its size (the binary is over 300 MB).
found=$(docker run --rm --platform linux/amd64 --network none --user 0 --entrypoint find "$image" / -xdev \
  \( -path '*@anthropic-ai*' -o -type f -name 'claude*' -o -type f -size +200M \) -print)
if [ -n "$found" ]; then
  printf 'ko      the image contains Claude Code:\n%s\n' "$found"
  exit 1
fi
echo "ok      no Claude Code in the image"

mount=()
[ -z "$claude_dir" ] || mount=(-v "$claude_dir:/opt/claude-code:ro")
docker run --rm -i --platform linux/amd64 --network none --read-only --tmpfs /tmp ${mount[@]+"${mount[@]}"} \
  --cap-drop ALL --security-opt no-new-privileges --entrypoint bash "$image" -s -- \
  "${claude_dir:+$claude_version}" "$(arg JSONNET_VERSION)" "$(arg ACME_SH_VERSION)" \
  "$(sed -n 's/^FROM rclone\/rclone:\([0-9.]*\)@.*/\1/p' "$root/Dockerfile")" <<'IN'
set -euo pipefail
failed=0
check() { # <label> <expected substring> <command…>
  local label=$1 want=$2 out; shift 2
  if out=$("$@" 2>&1 </dev/null) && [[ $out == *"$want"* ]]; then echo "ok      $label"
  else echo "ko      $label: expected '$want', got: ${out:0:300}"; failed=1; fi
}
check "user" "1500:1500" sh -c 'echo "$(id -u):$(id -g)"'
if [ -n "$1" ]; then
  check "claude (mounted)" "$1" env HOME=/tmp claude --version
  check "claude not writable" "" sh -c '! touch /opt/claude-code/claude'
fi
check "jsonnet (wrapper)" "v$2" jsonnet --version
check "no gmailctl" "" sh -c '! command -v gmailctl && test ! -e /usr/local/lib/gmailctl'
check "acme.sh" "$3" env HOME=/tmp /opt/acme.sh/acme.sh --version
check "rclone (binary)" "rclone v$4" env -i /usr/local/lib/rclone/rclone version --config ""
check "rclone hides its environment" "hidden" sh -c 'sleep 4 | MARK=zz /usr/local/lib/rclone/rclone rcat --config "" /tmp/x &
  sleep 2; p=$(pgrep -x rclone) && ! cat "/proc/$p/environ" 2>/dev/null && echo hidden'
check "rclone copies from a descriptor of its caller" "same" python3 -c '
import os, subprocess
open("/tmp/a", "w").write("same")
fd = os.open("/tmp/a", os.O_RDONLY)
os.rename("/tmp/a", "/tmp/b")
subprocess.run(["/usr/local/lib/rclone/rclone", "copyto", "--config", "", "--copy-links", "--ignore-existing",
                f"/proc/{os.getpid()}/fd/{fd}", "/tmp/c"], check=True)
print(open("/tmp/c").read())'
check "drive (wrapper)" "drive_remote" sh -c '! drive ls'
check "dropbox (wrapper)" "dropbox_remote" sh -c '! dropbox ls'
check "gh (binary)" "gh version" env HOME=/tmp /usr/local/lib/gh/gh --version
check "inbox-butler (import)" "" env PYTHONPATH=/usr/local/lib/inbox-butler python3 -B -c 'import inbox_butler'
check "tesseract fra" "fra" tesseract --list-langs
for t in gh inbox-butler jq git tmux tini sqlite3 python3 openssl ssh dig pdftotext exiftool; do
  check "$t" "/" sh -c "command -v $t"
done
for f in relay-entrypoint relay-loop relay-healthcheck relay-gh-merge; do check "$f" "" test -x "/usr/local/bin/$f"; done
exit "$failed"
IN
