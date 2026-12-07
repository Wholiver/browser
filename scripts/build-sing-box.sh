#!/bin/bash
set -euo pipefail

# build-sing-box.sh — Build a minimal arm64 macOS sing-box binary for Vellum Browser.
#
# Built-in proxy protocols in Vellum only require `with_quic` (Hysteria2/QUIC) and
# `with_utls` (VLESS/Reality/Trojan uTLS fingerprinting). Dropping the 14 unused
# tags (gVisor, WireGuard, Tailscale, OpenVPN, OpenConnect, Clash API, ACME, DHCP,
# USB/IP, Cloudflared, etc.) and building arm64-only with CGO_ENABLED=0 cuts the
# bundled binary from ~167 MB down to ~18-24 MB.
#
# To re-enable additional protocols for customSingBoxJSON (e.g. WireGuard), override:
#   SING_BOX_TAGS="with_quic,with_utls,with_wireguard" ./scripts/build-sing-box.sh

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

SING_BOX_VERSION="${SING_BOX_VERSION:-1.14.7}"
SING_BOX_REF="${SING_BOX_REF:-v${SING_BOX_VERSION}}"
SING_BOX_TAGS="${SING_BOX_TAGS:-with_quic,with_utls}"
OUT_BIN="${OUT_BIN:-$ROOT_DIR/vellum/Resources/bin/sing-box}"

if ! command -v go >/dev/null 2>&1; then
    echo "Error: Go toolchain not found in PATH." >&2
    exit 1
fi

TMP_DIR="$(mktemp -d /tmp/vellum-sing-box.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "Cloning sagernet/sing-box (${SING_BOX_REF})..."
git clone --depth 1 --branch "${SING_BOX_REF}" https://github.com/SagerNet/sing-box.git "$TMP_DIR/src"

mkdir -p "$(dirname "$OUT_BIN")"
TMP_OUT="$TMP_DIR/sing-box-arm64"

echo "Building slim arm64 sing-box v${SING_BOX_VERSION} (tags: ${SING_BOX_TAGS})..."
(
    cd "$TMP_DIR/src"
    CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 \
        go build -trimpath \
        -tags "${SING_BOX_TAGS}" \
        -ldflags="-s -w -buildid= -X github.com/sagernet/sing-box/constant.Version=${SING_BOX_VERSION}" \
        -o "$TMP_OUT" \
        ./cmd/sing-box
)

chmod +x "$TMP_OUT"
"$TMP_OUT" version
mv -f "$TMP_OUT" "$OUT_BIN"
echo "Installed slim sing-box to ${OUT_BIN} ($(du -h "$OUT_BIN" | cut -f1))"
