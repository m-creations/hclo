#!/usr/bin/env bash
set -euo pipefail

SOURCE_URL="${1:-https://github.com/h2o/h2o.git}"
VENDOR_PATH="vendor/h2o"
TEMP_DIR=$(mktemp -d)

cleanup() {
    rm -rf "$TEMP_DIR"
}

trap cleanup EXIT

echo "Source URL: $SOURCE_URL"
echo "Target path: $VENDOR_PATH"

# Check if vendor/h2o exists and has uncommitted changes
if [ -d "$VENDOR_PATH/.git" ]; then
    if ! git -C "$VENDOR_PATH" status --porcelain | grep -q '^'; then
        echo "Error: $VENDOR_PATH has a .git directory (is a full repo, not a subtree)"
        exit 1
    fi
fi

if [ -d "$VENDOR_PATH" ]; then
    if ! git status "$VENDOR_PATH" --porcelain | grep -q '^'; then
        echo "Removing existing $VENDOR_PATH..."
        git rm -r "$VENDOR_PATH" || true
        git commit -m "Remove vendor/h2o to re-add with materialized submodules" || true
    else
        echo "Error: $VENDOR_PATH has uncommitted changes. Stash or commit first."
        exit 1
    fi
fi

echo "Cloning $SOURCE_URL to $TEMP_DIR/h2o..."
git clone "$SOURCE_URL" "$TEMP_DIR/h2o"

echo "Materializing submodules..."
git -C "$TEMP_DIR/h2o" submodule update --init --recursive

echo "✓ Done. vendor/h2o now has materialized submodules as regular files in $TEMP_DIR."

echo "Adding as subtree..."
git subtree add --squash --prefix "$VENDOR_PATH" "$TEMP_DIR/h2o" HEAD

echo "✓ Done. vendor/h2o now has materialized submodules as regular files."
