#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Install the kyverno CLI, which tests the policies of tenants without a cluster
# (scripts/staging/test-policies.py, docs/adr/0014). Only the CLI: Kyverno itself
# never runs in a cluster of the platform. CI uses this script too.
#
# The version and its checksums are pinned here.
#
# Usage:  scripts/prereqs/install-kyverno.sh
# Env:    INSTALL_DIR  default: the first writable of $(brew --prefix)/bin and
#                      ~/.local/bin, else /usr/local/bin (sudo)
# Requires: curl, tar, sha256sum or shasum.
# ---------------------------------------------------------------------------
set -euo pipefail

VERSION=v1.20.0
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) ASSET=linux_x86_64 SHA256=06b8f3ca7b5626473be8fb4d343ad54ab84e317142766f72420e7d44b80942e2 ;;
  Linux-aarch64 | Linux-arm64) ASSET=linux_arm64 SHA256=7d002205369f8ebb8a5570efb6a1bfc4fa02e67ca74d6d8cf2f27783e0e54759 ;;
  Darwin-x86_64) ASSET=darwin_x86_64 SHA256=2e31ed3df7fda3252a74c897eb6b7b581e634e0759796b43ce0d2472d7376275 ;;
  Darwin-arm64) ASSET=darwin_arm64 SHA256=9f7e537bdf39ff4f1819d978aec791a4dafa1cfd382f75f53baf422702452149 ;;
  *) echo "Error: unsupported system $(uname -sm)" >&2; exit 1 ;;
esac

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
echo "==> Downloading kyverno $VERSION ($ASSET)"
curl -fsSLo "$TMP/kyverno.tar.gz" "https://github.com/kyverno/kyverno/releases/download/$VERSION/kyverno-cli_${VERSION}_$ASSET.tar.gz"
if command -v sha256sum >/dev/null 2>&1; then ACTUAL="$(sha256sum "$TMP/kyverno.tar.gz")"; else ACTUAL="$(shasum -a 256 "$TMP/kyverno.tar.gz")"; fi
[[ "${ACTUAL%% *}" == "$SHA256" ]] || { echo "Error: checksum mismatch (expected $SHA256, got ${ACTUAL%% *})" >&2; exit 1; }
tar -xzf "$TMP/kyverno.tar.gz" -C "$TMP" kyverno

if [[ -z "${INSTALL_DIR:-}" ]]; then
  for d in "$(command -v brew >/dev/null 2>&1 && brew --prefix)/bin" "$HOME/.local/bin"; do
    if [[ "$d" != "/bin" && -d "$d" && -w "$d" ]]; then INSTALL_DIR="$d"; break; fi
  done
  INSTALL_DIR="${INSTALL_DIR:-/usr/local/bin}"
fi
SUDO=""
mkdir -p "$INSTALL_DIR" 2>/dev/null || true
[[ -w "$INSTALL_DIR" ]] || SUDO="sudo"
$SUDO install -m 0755 "$TMP/kyverno" "$INSTALL_DIR/kyverno"
echo "Installed $INSTALL_DIR/kyverno"
