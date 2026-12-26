# Homebrew installation and releases

Plain Things uses a Homebrew cask for the packaged Mac app. The download is a standalone Developer ID-signed, notarized and stapled application for Apple silicon and macOS 27 or newer. Homebrew does not build the app from source, and it does not install the iPad app.

## Install and update

The first cask is published only after its verified public download is available. Once `Casks/plain-things.rb` is present in this repository:

```sh
brew tap smbrownai/plainthings https://github.com/smbrownai/PlainThings.git
brew install --cask smbrownai/plainthings/plain-things
```

To update:

```sh
brew update
brew upgrade --cask smbrownai/plainthings/plain-things
```

Uninstall with `brew uninstall --cask smbrownai/plainthings/plain-things`. The cask does not delete the app's saved buffers, preferences or Keychain credentials. Back up important notes before installing any testing prerelease.

## Release rules

Source updates and downloadable app releases are separate operations. A Homebrew download identifies an immutable public tag containing both the app version and timestamp build number. The cask pins that exact ZIP with SHA-256; it never uses a moving `latest` URL or disables checksum/quarantine checks. Its version includes both app and build versions, so a newer verified build can be offered without reusing an old download URL.

Only the verified Mac application and its checksum file are release assets. Private combined beta archives, iPad development packages, logs, debug symbols, source snapshots and signing credentials are excluded. Signed apps necessarily contain normal public Developer ID identity/profile metadata. Certificate private keys, account credentials and notarization profiles stay local.

## Prepare a release

First validate both apps and publish the exact source snapshot. Build and notarize the Mac app using your own local signing configuration and `scripts/release.sh`; see [signing](SIGNING_SETUP.md).

Then, from that clean public source checkout:

```sh
python3 -B scripts/test_homebrew_cask.py
python3 -B scripts/homebrew_cask.py prepare \
  --app '/local/path/Plain Things.app' \
  --output /local/new-release-directory \
  --commit <exact-public-source-commit>
python3 -B scripts/homebrew_cask.py verify /local/new-release-directory
```

The helper refuses an existing output directory, an unexpected payload, device-specific profiles, unsupported architecture/OS, unnotarized app or changed archive. It creates the canonical Mac ZIP, `SHA256SUMS`, public release metadata/notes, and the exact cask text. Filesystem metadata is stripped from the download, and signature/notarization checks are repeated after extraction.

Create a draft GitHub release targeting the recorded source commit and upload only the named Mac ZIP and `SHA256SUMS`. Verify the uploaded bytes, then publish the release. Keep versioned assets immutable: do not overwrite an existing release's download.

Finally publish the generated `plain-things.rb` as `Casks/plain-things.rb` through the source-safety workflow, after confirming the download is public. Run Homebrew's cask style/audit/fetch checks, and test installation into a temporary app directory before recommending the command. This order avoids publishing an installer that points to a missing or draft-only asset.
