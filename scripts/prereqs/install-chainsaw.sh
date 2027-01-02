#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Install the chainsaw CLI, which tests the golden-path charts on a throwaway kind cluster
# (scripts/golden-path/chainsaw.sh). CI uses this script too.
#
# The version and its checksums are pinned here.
#
# Usage:  scripts/prereqs/install-chainsaw.sh
# Env:    INSTALL_DIR  default: the first writable of $(brew --prefix)/bin and
#                      ~/.local/bin, else /usr/local/bin (sudo)
# Requires: curl, tar, sha256sum or shasum.
# ---------------------------------------------------------------------------
set -euo pipefail

VERSION=v0.2.15
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) ASSET=linux_amd64 SHA256=295d226c89f126c0a97775d364be149f47a810c8a3f9829ee410583d0c1abe3c ;;
  Linux-aarch64 | Linux-arm64) ASSET=linux_arm64 SHA256=fecf5f3ea74d11da2cd5d95a4c016d5d2543cbc4844ce21adf5e727e7ffd9e44 ;;
  Darwin-x86_64) ASSET=darwin_amd64 SHA256=ddb56002ff8c6265f55ec40c82eb0ef0dddec5127dd12d4fc5e7953453481f4b ;;
  Darwin-arm64) ASSET=darwin_arm64 SHA256=502bef17dd822217e82590e9ccf01c1e26a56b3fa34a835789b9af73e82a169a ;;
  *) echo "Error: unsupported system $(uname -sm)" >&2; exit 1 ;;
esac

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
echo "==> Downloading chainsaw $VERSION ($ASSET)"
curl -fsSLo "$TMP/chainsaw.tar.gz" "https://github.com/kyverno/chainsaw/releases/download/$VERSION/chainsaw_$ASSET.tar.gz"
if command -v sha256sum >/dev/null 2>&1; then ACTUAL="$(sha256sum "$TMP/chainsaw.tar.gz")"; else ACTUAL="$(shasum -a 256 "$TMP/chainsaw.tar.gz")"; fi
[[ "${ACTUAL%% *}" == "$SHA256" ]] || { echo "Error: checksum mismatch (expected $SHA256, got ${ACTUAL%% *})" >&2; exit 1; }
tar -xzf "$TMP/chainsaw.tar.gz" -C "$TMP" chainsaw

if [[ -z "${INSTALL_DIR:-}" ]]; then
  for d in "$(command -v brew >/dev/null 2>&1 && brew --prefix)/bin" "$HOME/.local/bin"; do
    if [[ "$d" != "/bin" && -d "$d" && -w "$d" ]]; then INSTALL_DIR="$d"; break; fi
  done
  INSTALL_DIR="${INSTALL_DIR:-/usr/local/bin}"
fi
SUDO=""
mkdir -p "$INSTALL_DIR" 2>/dev/null || true
[[ -w "$INSTALL_DIR" ]] || SUDO="sudo"
$SUDO install -m 0755 "$TMP/chainsaw" "$INSTALL_DIR/chainsaw"
echo "Installed $INSTALL_DIR/chainsaw"
