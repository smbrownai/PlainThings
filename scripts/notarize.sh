#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to your existing notarytool Keychain profile}"
APP="${APP_PATH:-$PWD/dist/PlainThings.app}"
codesign --verify --strict "$APP"
SIGNATURE="$(codesign -dv --verbose=2 "$APP" 2>&1)"
case "$SIGNATURE" in
    *"Authority=Developer ID Application:"*) ;;
    *) printf 'Sign this build with Developer ID Application before notarizing.\n' >&2; exit 1 ;;
esac
job="$(mktemp -d "$PWD/dist/notary.XXXXXXXX")"
ditto -c -k --keepParent "$APP" "$job/submission.zip"
SUBMISSION_EXIT=0
xcrun notarytool submit "$job/submission.zip" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > "$job/submission.json" || SUBMISSION_EXIT=$?
STATUS="$(plutil -extract status raw -o - "$job/submission.json" 2>/dev/null || true)"
SUBMISSION_ID="$(plutil -extract id raw -o - "$job/submission.json" 2>/dev/null || true)"
if [ "$SUBMISSION_EXIT" -ne 0 ] || [ "$STATUS" != "Accepted" ]; then
    printf 'Notarization was not accepted. See %s\n' "$job/submission.json" >&2
    if [ -n "$SUBMISSION_ID" ]; then
        xcrun notarytool log "$SUBMISSION_ID" --keychain-profile "$NOTARY_PROFILE" "$job/log.json" || true
    fi
    exit 1
fi
xcrun notarytool log "$SUBMISSION_ID" --keychain-profile "$NOTARY_PROFILE" "$job/log.json"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=2 "$APP"
APP_VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Contents/Info.plist")"
archive="$job/PlainThings-$APP_VERSION.zip"
ditto -c -k --keepParent "$APP" "$archive"
digest="$(shasum -a 256 "$archive" | awk '{print $1}')"
python3 scripts/release_checks.py verify "$archive" --app "$APP" --digest "$digest"
if [[ -n "${SOURCE_MANIFEST:-}" ]]; then
    python3 scripts/release_checks.py compare "$SOURCE_MANIFEST"
    cp "$SOURCE_MANIFEST" "$job/sources.json"
fi
printf '%s  %s\n' "$digest" "$(basename "$archive")" >"$job/SHA256SUMS"
if [[ ! -e "dist/PlainThings-$APP_VERSION.zip" ]]; then
    mv "$archive" "dist/PlainThings-$APP_VERSION.zip"
    archive="$PWD/dist/PlainThings-$APP_VERSION.zip"
fi
printf 'Notarized archive: %s\nVerification: %s\n' "$archive" "$job"
