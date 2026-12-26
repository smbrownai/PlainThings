#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
mkdir -p .build/ModuleCache dist
set --
if [[ -n "${DEVELOPER_PROFILE:-}" ]]; then
    : "${DEVELOPER_TEAM:?Set DEVELOPER_TEAM for a distribution build}"
    set -- -Xswiftc -DPLAINTHINGS_DISTRIBUTION
fi
swift build -c release "$@" --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security
APP="${APP_PATH:-$PWD/dist/PlainThings.app}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/PlainThings "$APP/Contents/MacOS/PlainThings"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -insert CFBundleVersion -string "$(date +%Y%m%d%H%M%S)" "$APP/Contents/Info.plist"
cp -R Sources/PlainThings/Resources/Fonts "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Resources/Legal"
cp LICENSE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/Legal/"
if [ -n "${BUNDLE_ID:-}" ]; then
    plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP/Contents/Info.plist"
fi
if [[ -n "${DEVELOPER_PROFILE:-}" ]]; then
    app_id="$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")"
    plutil -insert PlainThingsKeychainAccessGroup -string "$DEVELOPER_TEAM.$app_id" "$APP/Contents/Info.plist"
fi
swiftc -module-cache-path .build/ModuleCache scripts/make-icon.swift -o .build/make-icon
.build/make-icon "$PWD/dist/PlainThings.iconset"
iconutil -c icns dist/PlainThings.iconset -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
printf 'Development app: %s\n' "$APP"
