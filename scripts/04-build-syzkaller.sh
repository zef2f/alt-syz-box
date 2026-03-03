#!/bin/bash
#
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Copyright (C) 2025 Vasiliy Kovalev <kovalev@altlinux.org>

set -exo pipefail
source "$(dirname "$0")/01-setup-env.sh"

help() {
    echo "Usage: $0 [command]"
    echo ""
    echo "Clones, patches, configures, and builds the syzkaller (all by default)."
    echo ""
    echo "Commands:"
    echo "  clean         Clean all."
    echo "  init          Re-initializing the syzkaller directory and applying patches, if any."
    echo ""
    echo "Options:"
    echo "  -h, --help    Show this help message."
}

if [[ "$1" == "-h" || "$1" == "--help" ]]; then
    help
    exit 0
fi

COMMAND=$1

PATCH_DIR="$CONTAINER_REPO_DIR/patches/syzkaller"

echo "▶ Starting Syzkaller build..."

# Clean all ?
if [ -d "$SYZKALLER_DIR" ] && [[ "$COMMAND" == "clean" ]]; then
    echo "Clean all"
    pushd "$SYZKALLER_DIR"
    make clean -j`nproc`
    popd
    exit 0
fi

# Re-init ?
if [[ "$COMMAND" == "init" ]]; then
    echo "Re-initializing the syzkaller directory"
    rm -rf "$SYZKALLER_DIR"
fi

# Disable SSL verification if needed, common for corporate networks
git config --global http.sslVerify false

if [ ! -d "$SYZKALLER_DIR" ]; then
    mkdir -p "$SYZKALLER_DIR"
    echo "Cloning Syzkaller from $SYZKALLER_GIT_URL..."
    git clone --depth=1 --branch="$SYZKALLER_GIT_TAG" "$SYZKALLER_GIT_URL" "$SYZKALLER_DIR"

    if ls "$PATCH_DIR"/*.patch.applied 1> /dev/null 2>&1; then
        rename .applied "" "$PATCH_DIR"/*.patch.applied
    fi
else
    echo "Syzkaller directory $SYZKALLER_DIR already exists. Skipping clone."
fi

cd "$SYZKALLER_DIR"

# Apply patches if any exist
if [ -d "$PATCH_DIR" ] && [ -n "$(ls -A $PATCH_DIR/*.patch 2>/dev/null)" ]; then
    echo "▶ Applying syzkaller patches..."
    for patch in $PATCH_DIR/*.patch; do
        echo "Applying $(basename $patch)..."
        if git apply --check "$patch"; then
            git apply "$patch"
        elif git apply --reverse --check "$patch"; then
            echo "Patch $(basename "$patch") is already applied. Skipping."
            continue
        else
            echo "Failed to apply patch $(basename "$patch")."
            exit 1
        fi
        mv "$patch" "$patch".applied
    done
else
    echo "No syzkaller patches found to apply."
fi

# Check if there are new .txt files without corresponding .const files
# and generate them using syz-extract
# Note: some files have arch-specific .const files (e.g., dev_video4linux_amd64.const)
NEW_TXT_FILES=""
for txt_file in sys/linux/*.txt; do
    base_name="${txt_file%.txt}"
    const_file="${txt_file}.const"
    # Check for both .txt.const and arch-specific .const files
    if [ ! -f "$const_file" ] && ! ls "${base_name}"_*.const 1>/dev/null 2>&1; then
        NEW_TXT_FILES="$NEW_TXT_FILES $txt_file"
    fi
done

if [ -n "$NEW_TXT_FILES" ]; then
    echo "▶ Found new syscall description files without .const:"
    echo "$NEW_TXT_FILES"
    echo "▶ Building syz-extract..."
    make bin/syz-extract
    echo "▶ Extracting constants from kernel headers..."
    for txt_file in $NEW_TXT_FILES; do
        # syz-extract expects just the filename, not the full path
        filename=$(basename "$txt_file")
        echo "Extracting constants for $filename..."
        ./bin/syz-extract -os=linux -arch=amd64 -sourcedir="$KERNEL_DIR" -builddir="$KERNEL_BUILD_DIR" "$filename" || true
    done
fi

make -j"$(nproc)"

echo "✅ Syzkaller build finished successfully."
