#!/usr/bin/env bash
# Pins a Claude Code version in claude-code.env: downloads Anthropic's release manifest, checks its GPG signature
# against the published key fingerprint, and writes the version and the linux-x64 SHA-256.
# https://code.claude.com/docs/en/setup#binary-integrity-and-code-signing
# Usage: scripts/pin-claude-code.sh <version>
set -euo pipefail

# shellcheck source=/dev/null  # common.sh, next to this script
. "$(dirname "$0")/common.sh"

version=${1:-}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "usage: $0 <version> (e.g. 2.1.325)"
for t in curl gpg jq; do command -v "$t" >/dev/null || die "$t not found"; done

fingerprint=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
base=https://downloads.claude.ai
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GNUPGHOME="$tmp/gpg"
mkdir -m 700 "$GNUPGHOME"

curl -fsSL -o "$tmp/key.asc" "$base/keys/claude-code.asc" || die "cannot download the signing key"
for f in manifest.json manifest.json.sig; do
  curl -fsSL -o "$tmp/$f" "$base/claude-code-releases/$version/$f" || die "cannot download $f of $version"
done
gpg --batch --quiet --no-autostart --import "$tmp/key.asc" 2>/dev/null || die "cannot import the signing key"
# VALIDSIG ends with the primary key's fingerprint: the signature is good AND made by the published key.
gpg --batch --no-autostart --status-fd 1 --verify "$tmp/manifest.json.sig" "$tmp/manifest.json" 2>/dev/null |
  grep -qE "^\[GNUPG:\] VALIDSIG .* $fingerprint\$" || die "manifest signature not valid for $fingerprint"
ok "manifest of $version signed by Anthropic"

sha=$(jq -r '.platforms["linux-x64"].checksum // empty' "$tmp/manifest.json")
[[ $sha =~ ^[0-9a-f]{64}$ ]] || die "no linux-x64 checksum in the manifest"
pin="$RELAY_DIR/claude-code.env"
{
  grep '^#' "$pin"
  printf 'CLAUDE_CODE_VERSION=%s\nCLAUDE_CODE_SHA256=%s\n' "$version" "$sha"
} >"$tmp/pin"
cat "$tmp/pin" >"$pin"
ok "claude-code.env: $version ($sha)"
