#!/bin/bash
# Builds the release ZIP and its SHA-256 manifest in dist/mac-release. Pass the tag to check it against macos/VERSION.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(cat macos/VERSION)"
if [ -n "${1:-}" ] && [ "$1" != "mac-v$VERSION" ]; then
    echo "Tag $1 does not match macos/VERSION $VERSION." >&2
    exit 1
fi
./scripts/bundle.sh --universal
OUT=dist/mac-release
mkdir -p "$OUT"
rm -f "$OUT"/MacSniffer-*.zip "$OUT/SHA256SUMS.txt"
ditto -c -k --keepParent build/MacSniffer.app "$OUT/MacSniffer-$VERSION.zip"
(cd "$OUT" && shasum -a 256 "MacSniffer-$VERSION.zip" > SHA256SUMS.txt && cat SHA256SUMS.txt)
