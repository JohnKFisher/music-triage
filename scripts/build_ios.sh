#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

if [[ "$#" -ne 7 \
    || "$1" != "-destination" \
    || "$2" != "generic/platform=iOS" \
    || "$3" != "-archivePath" \
    || "$4" != /*.xcarchive \
    || "$5" != "-configuration" \
    || "$6" != "Debug" \
    || "$7" != "archive" ]]; then
    echo "This script accepts only the registered generic-device Debug archive action." >&2
    exit 2
fi

version="$(<VERSION)"
current_build="$(<BUILD_NUMBER)"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "VERSION must use three numeric components; got: $version" >&2
    exit 1
fi
if [[ ! "$current_build" =~ ^(0|[1-9][0-9]*)$ ]] || (( current_build >= 2147483647 )); then
    echo "BUILD_NUMBER must be a nonnegative supported integer; got: $current_build" >&2
    exit 1
fi

next_build=$((current_build + 1))
counter_tmp="$(mktemp "$ROOT_DIR/.BUILD_NUMBER.XXXXXX")"
trap 'rm -f "$counter_tmp"' EXIT
printf '%s\n' "$next_build" > "$counter_tmp"
mv "$counter_tmp" "$ROOT_DIR/BUILD_NUMBER"
trap - EXIT
printf 'Allocated Music Triage Internal archive build %s (previous %s).\n' \
    "$next_build" "$current_build"

exec /usr/bin/xcodebuild \
    -project "$ROOT_DIR/Music Triage.xcodeproj" \
    -scheme "Music Triage" \
    "$@" \
    "MARKETING_VERSION=$version" \
    "CURRENT_PROJECT_VERSION=$next_build" \
    "DEBUG_INFORMATION_FORMAT=dwarf-with-dsym"
