#!/bin/sh
# SPDX-FileCopyrightText: © 2023 m-creations GmbH
# SPDX-License-Identifier: AGPL-3.0-or-later

# Downloads a static curl binary with HTTP/3 support from
# https://github.com/stunnel/static-curl for this machine's architecture
# and libc.
#
# Usage: script/download-static-curl.sh [DEST_DIR]
# Installs DEST_DIR/curl (default: bench/); skips the download if that
# curl already reports HTTP/3 support.
set -eu

REPO=stunnel/static-curl
DEST_DIR=${1:-"$(dirname "$0")/../bench"}

if [ -x "$DEST_DIR/curl" ] && "$DEST_DIR/curl" --version 2>/dev/null | grep -qi http3; then
    echo "already installed: $DEST_DIR/curl ($("$DEST_DIR/curl" --version | head -1))"
    exit 0
fi

arch=$(uname -m)
case "$arch" in
armv7l) arch=armv7 ;;
armv5*) arch=armv5 ;;
esac

# glibc systems have GNU libc's ldd; musl systems (Alpine) say "musl" there.
if ldd --version 2>&1 | grep -qi musl; then
    libc=musl
else
    libc=glibc
fi

tag=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" |
    sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p')
[ -n "$tag" ] || { echo "FAIL: could not determine latest release tag" >&2; exit 1; }

asset="curl-linux-$arch-$libc-$tag.tar.xz"
url="https://github.com/$REPO/releases/download/$tag/$asset"

echo "downloading $asset ..."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/$asset" "$url" ||
    { echo "FAIL: no asset $asset for $arch/$libc at $url" >&2; exit 1; }
tar -xJf "$tmp/$asset" -C "$tmp"

mkdir -p "$DEST_DIR"
install -m 755 "$tmp/curl" "$DEST_DIR/curl"

"$DEST_DIR/curl" --version | head -1
"$DEST_DIR/curl" --version | grep -qi http3 ||
    { echo "FAIL: downloaded curl reports no HTTP3 feature" >&2; exit 1; }
echo "installed: $DEST_DIR/curl"
