#!/usr/bin/env bash
# Downloads a pinned Kyverno CLI release into ./bin
set -euo pipefail

VERSION="${KYVERNO_VERSION:-v1.19.2}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN_DIR="$ROOT/bin"

os="$(uname -s | tr '[:upper:]' '[:lower:]')"
arch="$(uname -m)"
case "$arch" in
  x86_64|amd64) arch="x86_64" ;;
  arm64|aarch64) arch="arm64" ;;
  *) echo "unsupported arch: $arch" >&2; exit 1 ;;
esac

if [[ -x "$BIN_DIR/kyverno" ]] && "$BIN_DIR/kyverno" version 2>/dev/null | grep -q "${VERSION#v}"; then
  echo "kyverno $VERSION already installed"; exit 0
fi

url="https://github.com/kyverno/kyverno/releases/download/${VERSION}/kyverno-cli_${VERSION}_${os}_${arch}.tar.gz"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
echo "downloading $url"
curl -fsSL "$url" -o "$tmp/kyverno.tar.gz"
tar -xzf "$tmp/kyverno.tar.gz" -C "$tmp" kyverno
mkdir -p "$BIN_DIR"
install -m 0755 "$tmp/kyverno" "$BIN_DIR/kyverno"
"$BIN_DIR/kyverno" version
