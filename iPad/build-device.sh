#!/bin/bash
# Development export only. This does not contact App Store Connect or upload a build.
set -euo pipefail
cd "$(dirname "$0")/.."
output="${PAD_OUTPUT:-$PWD/.build/iPadDevelopment}"
mkdir -p "$output"
options="${PAD_EXPORT_OPTIONS:-$PWD/iPad/Development.plist}"
if [[ ! -f "$options" ]]; then
    echo "Copy iPad/Development.example.plist to iPad/Development.plist and set your own teamID." >&2
    exit 1
fi
team="$(plutil -extract teamID raw "$options")"
if [[ "$team" == YOUR_TEAM_ID ]]; then echo "Set your own teamID in the local export options." >&2; exit 1; fi
xcodebuild -project iPad/PlainThingsPad.xcodeproj -scheme PlainThingsPad \
  -destination 'generic/platform=iOS' -derivedDataPath .build/iPadDevice \
  -configuration Release -archivePath "$output/PlainThingsPad.xcarchive" \
  DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Automatic archive
xcodebuild -exportArchive -archivePath "$output/PlainThingsPad.xcarchive" \
  -exportOptionsPlist "$options" -exportPath "$output/Export"
unzip -tq "$output/Export/PlainThingsPad.ipa"
unpacked="$(mktemp -d)"
trap 'rm -rf "$unpacked"' EXIT
ditto -x -k "$output/Export/PlainThingsPad.ipa" "$unpacked"
codesign --verify --deep --strict --verbose=2 "$unpacked/Payload/PlainThingsPad.app"
info="$unpacked/Payload/PlainThingsPad.app/Info.plist"
test "$(plutil -extract UIDeviceFamily json -o - "$info")" = '[2]'
test "$(plutil -extract CFBundleIdentifier raw "$info")" = 'com.plainthings.pad.prototype'
