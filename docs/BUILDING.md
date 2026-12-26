# Building and testing

Use Xcode 27+ / Swift 6.2+ on macOS 27+. Both apps target OS version 27 or newer.

## Mac

Run `bash scripts/regression.sh` for deterministic Swift tests, opt-in performance checks and the Python migration tests. Live services, user-library migration and interactive authentication tests have separate opt-in guards; the regression script clears inherited opt-ins.

Run `./scripts/build.sh` to create `dist/PlainThings.app` with an ad-hoc development signature. Build versions use local 24-hour timestamps. The source includes the icon, both bundled fonts and their license files. This command needs no Apple Developer account.

`bash scripts/test-staging.sh` checks local bundle packaging, extracted resources, checksum failures and stale-resource rejection. It does not upload a build.

## iPad

Open `iPad/PlainThingsPad.xcodeproj`, select the PlainThingsPad scheme, and choose an available iPad simulator. Run Command-U for unit/integration and UI tests. List available devices with `xcrun simctl list devices available`, then use a simulator ID:

```sh
xcodebuild -project iPad/PlainThingsPad.xcodeproj -scheme PlainThingsPad \
  -destination 'platform=iOS Simulator,id=SIMULATOR_ID' \
  -derivedDataPath .build/iPad -parallel-testing-enabled NO test
```

For an unsigned device Release compile:

```sh
xcodebuild -project iPad/PlainThingsPad.xcodeproj -scheme PlainThingsPad \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath .build/iPadRelease CODE_SIGNING_ALLOWED=NO build
```

XcodeGen is needed only when regenerating the project: `xcodegen generate --spec iPad/project.yml`. The manifest is the source of truth and the generated project is included. Test fixtures are synthetic, including intentionally malformed DOCX inputs. UI tests use isolated libraries. Native simulator animation waits can lengthen runs.

## Local configuration

Signing inputs, exported apps, test results and credentials are ignored by Git. Configure your own account in the app for live provider checks. Do not commit libraries, recovery keys, tokens or real documents used in testing. See [signing](SIGNING_SETUP.md) for optional device and distribution setup.
