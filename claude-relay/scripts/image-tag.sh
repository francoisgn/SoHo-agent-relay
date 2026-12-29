#!/usr/bin/env bash
# Prints the tag of the image for the committed Dockerfile and bin/ (all the image takes from this repository).
# Used by CI to publish and by deploy.sh to pull: same content, same tag, whatever the commit.
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
tree=$(git -C "$root" ls-tree HEAD claude-relay/Dockerfile claude-relay/bin)
[ "$(printf '%s\n' "$tree" | wc -l)" -eq 2 ] || { echo "Dockerfile or bin/ not found in HEAD" >&2; exit 1; }
printf 'src-%.16s\n' "$(printf '%s\n' "$tree" | git hash-object --stdin)"
