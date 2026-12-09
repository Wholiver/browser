#!/usr/bin/env bash
set -euo pipefail

# Build and vendor the upstream DuckDuckGo Autofill WebKit bundle (Apache-2.0)
# into lino/Resources/WebScripts/duckduckgo-autofill.js so xcodebuild requires
# no Node.js runtime during normal macOS builds.

DDG_AUTOFILL_VERSION="19.3.0"
DDG_AUTOFILL_REPO="https://github.com/duckduckgo/duckduckgo-autofill.git"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_FILE="$ROOT_DIR/lino/Resources/WebScripts/duckduckgo-autofill.js"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lino-ddg-autofill.XXXXXX")"

cleanup() {
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo "Cloning duckduckgo-autofill@${DDG_AUTOFILL_VERSION}..."
git clone --depth 1 --branch "$DDG_AUTOFILL_VERSION" "$DDG_AUTOFILL_REPO" "$WORK_DIR/autofill"

echo "Installing dependencies and building dist/autofill.js..."
pushd "$WORK_DIR/autofill" >/dev/null
npm ci --no-audit --no-fund
npm run build
popd >/dev/null

BUILT_FILE="$WORK_DIR/autofill/dist/autofill.js"
if [[ ! -f "$BUILT_FILE" ]]; then
    echo "Error: expected build output not found at $BUILT_FILE" >&2
    exit 1
fi

SHA256="$(shasum -a 256 "$BUILT_FILE" | awk '{print $1}')"
mkdir -p "$(dirname "$OUT_FILE")"

{
    printf '/*\n'
    printf ' * Built from https://github.com/duckduckgo/duckduckgo-autofill (tag %s)\n' "$DDG_AUTOFILL_VERSION"
    printf ' * License: Apache-2.0\n'
    printf ' * Source SHA-256: %s\n' "$SHA256"
    printf ' */\n'
    cat "$BUILT_FILE"
} > "$OUT_FILE"

SIZE_KB=$(( $(wc -c < "$OUT_FILE") / 1024 ))
echo "Wrote $OUT_FILE (${SIZE_KB} KB, sha256=${SHA256})"
