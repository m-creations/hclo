#!/usr/bin/env bash
# Builds nghttp2's h2load with HTTP/3 support from the vendored sources.
#
# Usage: scripts/build-h2load.sh [DEST_DIR]
# Installs DEST_DIR/h2load (default: bench/).
set -euo pipefail

here=$(dirname "$(readlink -f "$0")")
root=$(dirname "$here")
DEST_DIR=${1:-"$root/bench"}

NGTCP2_STAGE="$root/vendor/build-ngtcp2/stage"
LIBEV_STAGE="$root/vendor/build-libev/stage"
NGHTTP2_BUILD="$root/vendor/build-nghttp2"

if [ -x "$DEST_DIR/h2load" ] && LD_LIBRARY_PATH="$NGTCP2_STAGE/lib" "$DEST_DIR/h2load" -h 2>/dev/null | grep -q -- '--h3'; then
    echo "already installed: $DEST_DIR/h2load ($("$DEST_DIR/h2load" --version))"
    exit 0
fi

if [ ! -f "$NGTCP2_STAGE/lib/pkgconfig/libngtcp2_crypto_ossl.pc" ]; then
    echo "building ngtcp2's OpenSSL QUIC-TLS backend..."
    mkdir -p "$root/vendor/build-ngtcp2"
    cmake -S "$root/vendor/ngtcp2" -B "$root/vendor/build-ngtcp2" \
        -DENABLE_OPENSSL=ON -DENABLE_LIB_ONLY=ON -DBUILD_SHARED_LIBS=ON \
        -DBUILD_TESTING=OFF -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$NGTCP2_STAGE"
    cmake --build "$root/vendor/build-ngtcp2" -j"$(nproc)"
    cmake --install "$root/vendor/build-ngtcp2"
fi

if [ ! -f "$LIBEV_STAGE/lib/libev.a" ]; then
    echo "building libev (h2load's event loop; not packaged with headers here)..."
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    git clone --quiet --depth 1 https://github.com/enki/libev.git "$tmp/libev"
    ( cd "$tmp/libev" && ./configure --prefix="$LIBEV_STAGE" --disable-shared --enable-static >/dev/null
      make -j"$(nproc)" >/dev/null && make install >/dev/null )
fi

echo "building h2load..."
mkdir -p "$NGHTTP2_BUILD"
PKG_CONFIG_PATH="$NGTCP2_STAGE/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}" \
cmake -S "$root/vendor/nghttp2" -B "$NGHTTP2_BUILD" \
    -DCMAKE_PREFIX_PATH="$LIBEV_STAGE" \
    -DENABLE_HTTP3=ON -DENABLE_APP=ON -DCMAKE_BUILD_TYPE=Release
cmake --build "$NGHTTP2_BUILD" -j"$(nproc)" --target h2load

mkdir -p "$DEST_DIR"
cat > "$DEST_DIR/h2load" <<EOF
#!/bin/sh
# wrapper: h2load needs the staged ngtcp2 library on its library path
exec env LD_LIBRARY_PATH="$NGTCP2_STAGE/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}" "$NGHTTP2_BUILD/src/h2load" "\$@"
EOF
chmod +x "$DEST_DIR/h2load"

"$DEST_DIR/h2load" --version
"$DEST_DIR/h2load" -h | grep -q -- '--h3' ||
    { echo "FAIL: built h2load reports no --h3 option" >&2; exit 1; }
echo "installed: $DEST_DIR/h2load"
