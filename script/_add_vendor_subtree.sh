# this file must be sourced after setting the necessary vars

cleanup() {
    rm -rf "$TEMP_DIR"
}

trap cleanup EXIT

echo "Source URL: $SOURCE_URL"
echo "Target path: $VENDOR_PATH"

# Check if vendor/$DIR_NAME exists and has uncommitted changes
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
        git commit -m "Remove $VENDOR_PATH to re-add with materialized submodules" || true
    else
        echo "Error: $VENDOR_PATH has uncommitted changes. Stash or commit first."
        exit 1
    fi
fi

echo "Cloning $SOURCE_URL to $TEMP_DIR/$DIR_NAME..."
git clone "$SOURCE_URL" "$TEMP_DIR/$DIR_NAME"
git -C "$TEMP_DIR/$DIR_NAME" reset --hard $REVISION

echo "Materializing submodules..."
git -C "$TEMP_DIR/$DIR_NAME" submodule update --init --recursive

echo "Flattening submodules into plain files..."
find "$TEMP_DIR/$DIR_NAME" -mindepth 2 -name .git -prune -exec rm -rf {} +
git -C "$TEMP_DIR/$DIR_NAME" rm -r --cached -q .
git -C "$TEMP_DIR/$DIR_NAME" add -A
git -C "$TEMP_DIR/$DIR_NAME" commit -q -m "Flatten submodules into plain files"

echo "Adding as subtree..."
git subtree add --squash --prefix "$VENDOR_PATH" "$TEMP_DIR/$DIR_NAME" HEAD

echo "✓ Done. $VENDOR_PATH now has materialized submodules as regular files in $TEMP_DIR."
