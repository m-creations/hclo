#!/usr/bin/env bash
set -euo pipefail

SOURCE_URL="https://github.com/nghttp2/nghttp2.git"
REVISION=v1.69.0
DIR_NAME=nghttp2
VENDOR_PATH="vendor/$DIR_NAME"
TEMP_DIR=$(mktemp -d)

here=$(dirname $(readlink -f $0))

source $here/_add_vendor_subtree.sh
