#!/bin/bash
# Local-only staging rehearsal. Never signs for distribution or submits to Apple.
set -euo pipefail
cd "$(dirname "$0")/.."
unset BUNDLE_ID DEVELOPER_PROFILE
mkdir -p .build
run="$(mktemp -d "$PWD/.build/rehearsal.XXXXXXXX")"
python3 scripts/release_checks.py manifest "$run/sources.json"
for pass in 1 2; do
    stage="$(mktemp -d "$run/clean.XXXXXXXX")"
    export APP_PATH="$stage/Plain Things.app"
    ./scripts/build.sh
    archive="$stage/test.zip"
    ditto -c -k --keepParent "$APP_PATH" "$archive"
    digest="$(shasum -a 256 "$archive" | awk '{print $1}')"
    python3 scripts/release_checks.py verify-local "$archive" --app "$APP_PATH" --digest "$digest"
    if python3 scripts/release_checks.py verify-local "$archive" --app "$APP_PATH" --digest bad; then exit 1; fi
    touch "$APP_PATH/Contents/Resources/stale-fixture"
    codesign --force --sign - "$APP_PATH"
    stale="$stage/stale.zip"
    ditto -c -k --keepParent "$APP_PATH" "$stale"
    if python3 scripts/release_checks.py verify-local "$stale" --app "$APP_PATH" --digest "$(shasum -a 256 "$stale" | awk '{print $1}')"; then exit 1; fi
    python3 scripts/release_checks.py compare "$run/sources.json"
    echo "PASS clean stage $pass, digest and stale-resource rejection"
done
