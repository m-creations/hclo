#!/usr/bin/env bash
set -euo pipefail

SOURCE_URL="https://github.com/ngtcp2/ngtcp2.git"
REVISION=v1.16.0
DIR_NAME=ngtcp2
VENDOR_PATH="vendor/$DIR_NAME"
TEMP_DIR=$(mktemp -d)

here=$(dirname $(readlink -f $0))

source $here/_add_vendor_subtree.sh
