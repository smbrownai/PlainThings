# Homebrew installation and releases

Plain Things uses a Homebrew cask for the packaged Mac app. The download is a standalone Developer ID-signed, notarized and stapled application for Apple silicon and macOS 27 or newer. Homebrew does not build the app from source, and it does not install the iPad app.

## Install and update

Install from this repository’s tap:

```sh
brew tap smbrownai/plainthings https://github.com/smbrownai/PlainThings.git
brew install --cask smbrownai/plainthings/plain-things@beta
```

If a manually installed `Plain Things.app` is already in the destination directory, quit it and move only that app bundle aside first. Preserve the local library, preferences and Keychain entries.

To update:

```sh
brew update
brew upgrade --cask smbrownai/plainthings/plain-things@beta
```

Uninstall with `brew uninstall --cask smbrownai/plainthings/plain-things@beta`. The cask does not delete the app's saved buffers, preferences or Keychain credentials. Back up important notes before installing any testing prerelease.

The beta channel is named `plain-things@beta`; a stable cask will be introduced separately when a stable release is ready. Fully qualified installation is an explicit trust decision for this cask. For maintainer audits, review the definition and, if requested by Homebrew, use `brew trust --cask smbrownai/plainthings/plain-things@beta` rather than trusting every cask in the tap.

The tap records the intentionally supported beta version in `audit_exceptions/github_prerelease_allowlist.json`. This is scoped to the exact cask version/build, not a blanket exception for future prereleases. Download, SHA-256, architecture, OS and signature checks remain in force.

## Release rules

Source updates and downloadable app releases are separate operations. A Homebrew download identifies an immutable public tag containing both the app version and timestamp build number. The cask pins that exact ZIP with SHA-256; it never uses a moving `latest` URL or disables checksum/quarantine checks. Its version includes both app and build versions, so a newer verified build can be offered without reusing an old download URL.

Each new Mac release includes a ZIP, a signed installer (.pkg) for the same app, and SHA256SUMS with both digests. The installer targets /Applications. Homebrew continues to use the ZIP. Private combined beta archives, iPad development packages, logs, debug symbols, source snapshots and signing credentials are excluded. Signed apps necessarily contain normal public Developer ID identity/profile metadata. Certificate private keys, account credentials and notarization profiles stay local.

## Prepare a release

First validate both apps and publish the exact source snapshot. Build and notarize the Mac app using your own local signing configuration and `scripts/release.sh`; see [signing](SIGNING_SETUP.md).

For packaging, keep `NOTARY_PROFILE` set to your local notarytool profile and have one valid Developer ID Installer certificate and private key for the app signing team. Run these commands from the clean public source checkout.

```sh
python3 -B scripts/test_homebrew_cask.py
python3 -B scripts/homebrew_cask.py prepare \
  --app '/local/path/Plain Things.app' \
  --output /local/new-release-directory \
  --commit <exact-public-source-commit>
python3 -B scripts/homebrew_cask.py verify /local/new-release-directory
```

The helper refuses an existing output directory, an unexpected payload, device-specific profiles, unsupported architecture/OS, unnotarized app or changed archive. It builds the installer from the ZIP contents, signs it, submits it separately for notarization, staples the ticket and checks Gatekeeper acceptance and payload equality. It creates the canonical Mac ZIP, matching .pkg, `SHA256SUMS`, public release metadata/notes, and the exact cask text. Filesystem metadata is stripped from the download, and signature/notarization checks are repeated after extraction.

Create a draft GitHub release targeting the recorded source commit and upload only the named Mac ZIP, matching .pkg and `SHA256SUMS`. Compare all three draft downloads with the local files and run `shasum -a 256 -c SHA256SUMS` before publishing. Repeat these checks on the public downloads. Keep versioned assets immutable: do not overwrite an existing release's download.

Finally publish the generated `plain-things@beta.rb` as `Casks/plain-things@beta.rb` and its generated `github_prerelease_allowlist.json` under `audit_exceptions/` through the source-safety workflow, after confirming the download is public. Run Homebrew's cask style/audit/fetch checks, and test installation into a temporary app directory before recommending the command. This order avoids publishing an installer that points to a missing or draft-only asset.
