#!/usr/bin/env bash
# Installs the pinned gitleaks (linux x64) into ${GITLEAKS_BIN_DIR:-$HOME/.local/bin}, without sudo.
# The tarball's SHA-256 is checked before anything is installed. The version and checksum are the one place they
# live: the CI `secrets` job runs this script too. No env var or flag overrides the checksum.
# Exit 1, with one `install-gitleaks: <reason>` line on stderr and the destination untouched: another
# architecture, a failed download, a checksum mismatch.
set -euo pipefail
GITLEAKS_VERSION=8.30.1
GITLEAKS_SHA256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb

die() { echo "install-gitleaks: $*" >&2; exit 1; }
BIN_DIR="${GITLEAKS_BIN_DIR:-$HOME/.local/bin}"

if [ -x "$BIN_DIR/gitleaks" ] && [ "$("$BIN_DIR/gitleaks" version 2>/dev/null || true)" = "$GITLEAKS_VERSION" ]; then
  echo "gitleaks $GITLEAKS_VERSION already installed"
  exit 0
fi
[ "$(uname -m)" = x86_64 ] || die "unsupported architecture $(uname -m) (only x86_64 has a pinned checksum)"

url="https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/gitleaks.tar.gz" "$url" || die "download failed: $url"
actual="$(sha256sum "$tmp/gitleaks.tar.gz" | cut -d' ' -f1)"
[ "$actual" = "$GITLEAKS_SHA256" ] || die "checksum mismatch for $url (expected $GITLEAKS_SHA256, got $actual); nothing installed"
tar -xzf "$tmp/gitleaks.tar.gz" -C "$tmp" gitleaks || die "could not extract gitleaks from the download"
mkdir -p "$BIN_DIR"
install -m 755 "$tmp/gitleaks" "$BIN_DIR/gitleaks"
echo "installed gitleaks $GITLEAKS_VERSION in $BIN_DIR"
case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) echo "$BIN_DIR is not on your PATH: open a new terminal (Ubuntu's ~/.profile adds ~/.local/bin)" ;;
esac
