#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${DEVELOPER_TEAM:?Set DEVELOPER_TEAM to your Apple Developer team ID}"
: "${DEVELOPER_ID:?Set DEVELOPER_ID to your Developer ID Application signing identity}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to an existing notarytool Keychain profile}"
: "${DEVELOPER_PROFILE:?Set DEVELOPER_PROFILE to the Plain Things Developer ID profile}"
mkdir -p dist
version="$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)"
stage="$(mktemp -d "$PWD/dist/release-$version.XXXXXXXX")"
export SOURCE_MANIFEST="$stage/sources.json"
python3 scripts/release_checks.py manifest "$SOURCE_MANIFEST"
python3 scripts/profile.py "$DEVELOPER_PROFILE" "$DEVELOPER_ID" "$stage/entitlements.plist"
bash scripts/regression.sh >"$stage/regression.log" 2>&1 || { echo "Tests failed. See $stage/regression.log"; exit 1; }
destination="${APP_PATH:-$PWD/dist/PlainThings-$version/Plain Things.app}"
export APP_PATH="$stage/Plain Things.app"
./scripts/build.sh
cp "$DEVELOPER_PROFILE" "$APP_PATH/Contents/embedded.provisionprofile"
codesign --force --options runtime --timestamp --entitlements "$stage/entitlements.plist" --sign "$DEVELOPER_ID" "$APP_PATH"
codesign --verify --strict --verbose=2 "$APP_PATH"
python3 scripts/release_checks.py compare "$SOURCE_MANIFEST"
./scripts/notarize.sh
if [[ ! -e "$destination" ]]; then
    mkdir -p "$(dirname "$destination")"
    mv "$APP_PATH" "$destination"
else
    echo "Preserved existing app. Verified app is at $APP_PATH"
fi
