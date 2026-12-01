#!/bin/bash
set -eu

derived_data=${1:-app/.build/xcode}
revision=$(git rev-parse --verify 'HEAD^{commit}')
if [[ ! $revision =~ ^[0-9a-f]{40}$ ]]; then
    echo 'The checked-out commit must have a full Git revision.' >&2
    exit 1
fi

# Xcode processes and signs this plist with the rest of the Development app.
metadata=$(mktemp -d)
trap 'rm -f "$metadata/Info.plist"; rmdir "$metadata"' EXIT
plutil -convert xml1 -o "$metadata/Info.plist" app/Info.plist
plutil -insert DockGroveReviewRevision -string "$revision" "$metadata/Info.plist"
xcodebuild build -project app/DockGrove.xcodeproj -scheme DockGrove -configuration Development \
    -derivedDataPath "$derived_data" INFOPLIST_FILE="$metadata/Info.plist"

plist="$derived_data/Build/Products/Development/DockGrove.app/Contents/Info.plist"
if [[ $(plutil -extract DockGroveReviewRevision raw "$plist") != "$revision" ]]; then
    echo 'The built Development app does not identify the checked-out commit.' >&2
    exit 1
fi
