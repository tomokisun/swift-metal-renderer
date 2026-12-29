#!/bin/bash
# Build an Apple Silicon release for local inspection without a signing team.
# Distribution outside the local machine requires the owner's signing workflow.
set -euo pipefail
folder="${1:?Supply a new destination directory}"
derived="${2:-.build/mac-release}"
name=ArgentStudio.app
archive=Argent-Studio-macOS.zip
if test -e "$folder/$name" || test -e "$folder/$archive"; then
    echo "Choose a destination without an existing app or archive." >&2
    exit 1
fi
mkdir -p "$folder"
xcodebuild -project Argent.xcodeproj -scheme ArgentStudio -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" \
    'CODE_SIGN_IDENTITY=-' CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    ENABLE_HARDENED_RUNTIME=YES ONLY_ACTIVE_ARCH=YES build
ditto --noextattr --noqtn "$derived/Build/Products/Release/$name" "$folder/$name"
codesign --verify --deep --strict "$folder/$name"
codesign -d --entitlements - --xml "$folder/$name" 2>/dev/null | python3 -c 'import plistlib,sys
flags=plistlib.loads(sys.stdin.buffer.read())
assert flags["com.apple.security.app-sandbox"]
assert flags["com.apple.security.files.user-selected.read-write"]
assert not flags.get("com.apple.security.get-task-allow")'
ditto -c -k --norsrc --noextattr --keepParent "$folder/$name" "$folder/$archive"
unzip -tq "$folder/$archive"
