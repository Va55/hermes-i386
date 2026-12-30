#!/bin/bash
# sign-dist.sh — detached-sign dist/SHA256SUMS with GPG.
#
# Usage: bash scripts/sign-dist.sh
# Environment:
#   GPG_KEY          key id/fingerprint to sign with (default: gpg default key)
#   GPG_PASSPHRASE_FILE optional --pinentry-mode loopback passphrase file
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
DIST="$ROOT/dist"

command -v gpg >/dev/null 2>&1 || { echo "error: gpg not installed" >&2; exit 1; }
[ -f "$DIST/SHA256SUMS" ] || { echo "error: missing $DIST/SHA256SUMS" >&2; exit 1; }

args=(--batch --yes --detach-sign --armor --output "$DIST/SHA256SUMS.sig")
if [ -n "${GPG_KEY:-}" ]; then
    args+=(--local-user "$GPG_KEY")
fi
if [ -n "${GPG_PASSPHRASE_FILE:-}" ]; then
    args+=(--pinentry-mode loopback --passphrase-file "$GPG_PASSPHRASE_FILE")
fi
gpg "${args[@]}" "$DIST/SHA256SUMS"
echo ">>> wrote $DIST/SHA256SUMS.sig"
