#!/usr/bin/env bash
# Downloads pinned kind, kubectl and helm into ./bin, verifying SHA-256 checksums.
# Docker itself must already be installed (it needs root, so it is not done here).
set -euo pipefail

KIND_VERSION="${KIND_VERSION:-v0.33.0}"
KUBECTL_VERSION="${KUBECTL_VERSION:-v1.37.4}"
HELM_VERSION="${HELM_VERSION:-v4.3.3}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/bin"
mkdir -p "$BIN"

os="$(uname -s | tr '[:upper:]' '[:lower:]')"
case "$(uname -m)" in
  x86_64|amd64) arch=amd64 ;;
  arm64|aarch64) arch=arm64 ;;
  *) echo "unsupported arch" >&2; exit 1 ;;
esac

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

verify() { # <file> <expected-sha256>
  echo "$2  $1" | sha256sum -c --quiet - || { echo "checksum mismatch for $1" >&2; exit 1; }
}

if [[ ! -x "$BIN/kind" ]] || ! "$BIN/kind" version | grep -q "${KIND_VERSION}"; then
  echo "installing kind $KIND_VERSION"
  base="https://github.com/kubernetes-sigs/kind/releases/download/${KIND_VERSION}"
  curl -fsSL "$base/kind-${os}-${arch}" -o "$tmp/kind"
  want="$(curl -fsSL "$base/kind-${os}-${arch}.sha256sum" | awk '{print $1}')"
  verify "$tmp/kind" "$want"
  install -m 0755 "$tmp/kind" "$BIN/kind"
fi

if [[ ! -x "$BIN/kubectl" ]] || ! "$BIN/kubectl" version --client 2>/dev/null | grep -q "${KUBECTL_VERSION}"; then
  echo "installing kubectl $KUBECTL_VERSION"
  base="https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/${os}/${arch}"
  curl -fsSL "$base/kubectl" -o "$tmp/kubectl"
  verify "$tmp/kubectl" "$(curl -fsSL "$base/kubectl.sha256")"
  install -m 0755 "$tmp/kubectl" "$BIN/kubectl"
fi

if [[ ! -x "$BIN/helm" ]] || ! "$BIN/helm" version --short 2>/dev/null | grep -q "${HELM_VERSION}"; then
  echo "installing helm $HELM_VERSION"
  f="helm-${HELM_VERSION}-${os}-${arch}.tar.gz"
  curl -fsSL "https://get.helm.sh/$f" -o "$tmp/$f"
  want="$(curl -fsSL "https://get.helm.sh/$f.sha256sum" | awk '{print $1}')"
  verify "$tmp/$f" "$want"
  tar -xzf "$tmp/$f" -C "$tmp" "${os}-${arch}/helm"
  install -m 0755 "$tmp/${os}-${arch}/helm" "$BIN/helm"
fi

"$BIN/kind" version; "$BIN/kubectl" version --client | head -1; "$BIN/helm" version --short
