#!/bin/sh
# Apply the walite-telegram patches to a telegram-macos checkout.
#
# Usage: ./apply.sh /path/to/telegram-macos [--with-xcode27] [--with-branding] [--force]
#
#   --with-xcode27   also apply patches/02-build-xcode27.patch
#   --with-branding  also apply patches/03-branding.patch
#   --force          continue even if the target is not at the base commit
#
# Patches are checked before anything is applied. Patches that are already
# applied (reverse check succeeds) are skipped, so the script can be re-run.

set -eu

BASE_COMMIT=7b3a0836dc8f5e68be862ad1315791f9ee743863
TELEGRAM_IOS_COMMIT=fb0e62ba8a147f0821da6aa63c09da7d79a10111
SPARKLE_COMMIT=48d0f5548afe94f1a11747e4c096a2b167eb58c2

HERE=$(cd "$(dirname "$0")" && pwd)
PATCHES="$HERE/patches"

usage() {
    echo "Usage: $0 /path/to/telegram-macos [--with-xcode27] [--with-branding] [--force]" >&2
    exit 2
}

[ $# -ge 1 ] || usage
TARGET=$1
shift

WITH_XCODE27=no
WITH_BRANDING=no
FORCE=no
for arg in "$@"; do
    case "$arg" in
        --with-xcode27) WITH_XCODE27=yes ;;
        --with-branding) WITH_BRANDING=yes ;;
        --force) FORCE=yes ;;
        *) usage ;;
    esac
done

if [ ! -d "$TARGET" ] || ! git -C "$TARGET" rev-parse --git-dir >/dev/null 2>&1; then
    echo "error: $TARGET is not a git checkout of telegram-macos" >&2
    exit 1
fi

# 1. Base commit check
HEAD_COMMIT=$(git -C "$TARGET" rev-parse HEAD)
if [ "$HEAD_COMMIT" != "$BASE_COMMIT" ]; then
    echo "warning: $TARGET HEAD is $HEAD_COMMIT, expected base $BASE_COMMIT" >&2
    if [ "$FORCE" != yes ]; then
        echo "error: refusing to continue without --force" >&2
        exit 1
    fi
    echo "warning: continuing because --force was given; patches may not apply" >&2
fi

# 2. Submodules must be initialised. This script does not run git submodule update.
check_submodule() {
    name=$1
    expected=$2
    dir="$TARGET/submodules/$name"
    if [ ! -e "$dir/.git" ]; then
        echo "error: submodules/$name is not initialised in $TARGET" >&2
        echo "       run this yourself, then re-run apply.sh:" >&2
        echo "       git -C $TARGET submodule update --init --recursive" >&2
        exit 1
    fi
    actual=$(git -C "$dir" rev-parse HEAD)
    if [ "$actual" != "$expected" ]; then
        echo "warning: submodules/$name is at $actual, expected $expected" >&2
        if [ "$FORCE" != yes ]; then
            echo "error: refusing to continue without --force" >&2
            exit 1
        fi
    fi
}
check_submodule telegram-ios "$TELEGRAM_IOS_COMMIT"
check_submodule Sparkle "$SPARKLE_COMMIT"

# Build the list of "repo|patch|label" entries to process, in order.
LIST=$(mktemp "${TMPDIR:-/tmp}/walite-apply.XXXXXX")
trap 'rm -f "$LIST"' EXIT

add() {
    printf '%s|%s|%s|%s\n' "$1" "$2" "$3" "$4" >> "$LIST"
}
add "$TARGET" "$PATCHES/01-whatsapp.patch" 01-whatsapp yes
if [ "$WITH_XCODE27" = yes ]; then
    add "$TARGET" "$PATCHES/02-build-xcode27.patch" 02-build-xcode27 yes
fi
if [ "$WITH_BRANDING" = yes ]; then
    add "$TARGET" "$PATCHES/03-branding.patch" 03-branding yes
fi
add "$TARGET/submodules/telegram-ios" "$PATCHES/submodules/telegram-ios.patch" submodules/telegram-ios no
add "$TARGET/submodules/Sparkle" "$PATCHES/submodules/Sparkle.patch" submodules/Sparkle no

# Pass 1: decide what to do with each patch, without changing anything.
ACTIONS=$(mktemp "${TMPDIR:-/tmp}/walite-actions.XXXXXX")
trap 'rm -f "$LIST" "$ACTIONS"' EXIT
failed=0
while IFS='|' read -r repo patch label three; do
    if [ ! -f "$patch" ]; then
        echo "  FAIL  $label: patch file missing: $patch" >&2
        failed=1
        continue
    fi
    if git -C "$repo" apply --reverse --check "$patch" >/dev/null 2>&1; then
        echo "  skip  $label: already applied"
        printf 'skip|%s|%s|%s\n' "$repo" "$patch" "$label" >> "$ACTIONS"
    elif git -C "$repo" apply --check "$patch" >/dev/null 2>&1; then
        echo "  ready $label"
        printf 'apply|%s|%s|%s|%s\n' "$repo" "$patch" "$label" "$three" >> "$ACTIONS"
    else
        echo "  FAIL  $label: does not apply to $repo" >&2
        failed=1
    fi
done < "$LIST"

if [ "$failed" -ne 0 ]; then
    echo "error: nothing was applied; the target is unchanged" >&2
    exit 1
fi

# Pass 2: apply the patches that are ready.
applied=0
while IFS='|' read -r action repo patch label three; do
    [ "$action" = apply ] || continue
    if [ "$three" = yes ]; then
        git -C "$repo" apply --3way "$patch"
    else
        git -C "$repo" apply "$patch"
    fi
    echo "  apply $label"
    applied=$((applied + 1))
done < "$ACTIONS"

echo "done: $applied patch(es) applied, $(grep -c '^skip|' "$ACTIONS") already present"
