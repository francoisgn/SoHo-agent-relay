#!/usr/bin/env bash
# Downloads the Claude Code binary (linux-x64) from Anthropic into <dir>/<version>/claude and checks its SHA-256.
# deploy.sh runs it on the Docker host (piped over ssh: keep it self-contained); CI runs it to test the image.
# Already there with the right checksum: nothing is downloaded. Wrong checksum: fails, nothing is installed.
# Usage: scripts/fetch-claude-code.sh <dir> <version> <sha256>
set -euo pipefail

dir=${1:?usage: fetch-claude-code.sh <dir> <version> <sha256>} version=${2:?missing version} sha=${3:?missing sha256}
bin="$dir/$version/claude"
matches() { echo "$sha  $1" | sha256sum -c - >/dev/null 2>&1; }

if [ -e "$bin" ]; then
  matches "$bin" || { echo "$bin does not match the pinned SHA-256: remove $dir/$version and retry" >&2; exit 1; }
  echo "$version already there, checksum ok"
  exit 0
fi

mkdir -p "$dir"
chmod 755 "$dir"
tmp=$(mktemp -d "$dir/.tmp.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
curl -fsSL --retry 3 -o "$tmp/claude" "https://downloads.claude.ai/claude-code-releases/$version/linux-x64/claude" ||
  { echo "download of Claude Code $version failed" >&2; exit 1; }
matches "$tmp/claude" || { echo "SHA-256 mismatch for Claude Code $version: not installed" >&2; exit 1; }
chmod 755 "$tmp" "$tmp/claude"
# A leftover empty directory (Docker creates a missing mount source) must not receive the new one inside it.
if [ -d "$dir/$version" ]; then rmdir "$dir/$version"; fi
mv "$tmp" "$dir/$version"
echo "$version downloaded, checksum ok"
