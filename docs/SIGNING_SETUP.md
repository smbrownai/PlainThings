# Signing your own builds

The repository contains no developer-team identity, provisioning profile, certificate, private key, notarytool credential or prebuilt app. The normal Mac build is ad-hoc signed. Simulator tests do not require a personal signing identity.

## iPad devices

Select your own development team in Xcode for device runs. For the development export script, copy `iPad/Development.example.plist` to the ignored `iPad/Development.plist` and replace `YOUR_TEAM_ID` with your own team ID. Run `./iPad/build-device.sh`; its archive and IPA stay under `.build/`. `PAD_EXPORT_OPTIONS` can select another local export-options file.

## Mac distribution

The optional release scripts require these environment variables to be supplied locally:

- `DEVELOPER_TEAM`: your Apple Developer team ID.
- `DEVELOPER_ID`: your Developer ID Application identity in Keychain.
- `DEVELOPER_PROFILE`: path to your matching Developer ID provisioning profile.
- `NOTARY_PROFILE`: your own notarytool Keychain profile name.

Run `./scripts/release.sh` only when ready to submit your signed app to Apple for notarization. That workflow runs regressions, checks the profile against your identity, signs, notarizes, staples and verifies the extracted ZIP. The development build script alone does not notarize or upload.

For distribution, the build embeds `PlainThingsKeychainAccessGroup` from your team and bundle identifier. The profile and signed entitlements must authorize that same group. Development builds retain their separate non-distribution Keychain behavior. Changing a bundle identifier or signing team can affect access to existing credentials; use an isolated test library when testing a fork.

Keep real values in your own shell environment or an ignored local configuration file. Do not commit certificate exports, provisioning profiles, logs, account details or credentials. Distribution artifacts remain in ignored `dist/` and `.build/` directories.
