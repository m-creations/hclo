#!/usr/bin/env bash
set -euo pipefail

SOURCE_URL="https://github.com/h2o/h2o.git"
REVISION=master
DIR_NAME=h2o
VENDOR_PATH="vendor/$DIR_NAME"
TEMP_DIR=$(mktemp -d)

here=$(dirname $(readlink -f $0))

source $here/_add_vendor_subtree.sh
