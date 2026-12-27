# Plain Things

A native Swift scratchpad for macOS and iPadOS 27 and later, inspired by Notes, TextEdit, BBEdit, [Heynote](https://heynote.com/), and the many other text editors and buffers I've used over the years.

Plain Things provides persistent text buffers with a sidebar, pinned Quick Access, syntax highlighting, search and replace, optional AI assistance, and manual GitHub repository/Gist transfers. It also supports structural editing blocks, local version history, optional local encryption, and optional encrypted iCloud Drive folder sync. The Mac and iPad apps keep independent local libraries.

## Install on Mac

Requires Apple silicon and macOS 27 or newer. Choose the signed installer (.pkg) to install in Applications, or unzip the app and move it there yourself. The current Mac beta is [0.9.7.7 (build 20261227080915)](https://github.com/smbrownai/PlainThings/releases/tag/v0.9.7.7-20261227080915).

If you prefer Homebrew, use the following commands.

```sh
brew tap smbrownai/plainthings https://github.com/smbrownai/PlainThings.git
brew install --cask smbrownai/plainthings/plain-things@beta
```

Update with `brew update` followed by `brew upgrade --cask smbrownai/plainthings/plain-things@beta`. Downloads are Developer ID-signed, notarized and pinned by SHA-256. See [Homebrew releases](docs/HOMEBREW.md) for details. Homebrew installs the Mac app only.

If a manually installed `Plain Things.app` already occupies the destination, quit it and move that app bundle aside before installation. Keep its Application Support library, preferences and credentials. The cask's uninstall operation does not delete those data.

## Build and test

Requires Xcode 27+ with Swift 6.2+ on macOS 27+. No third-party Swift package dependencies are fetched.

```sh
./scripts/test.sh
./scripts/build.sh
open dist/PlainThings.app
```

For the Mac regression suite, including Python migration tests and performance checks:

```sh
bash scripts/regression.sh
```

For iPad, open `iPad/PlainThingsPad.xcodeproj` and choose the PlainThingsPad scheme and an iPad simulator. Press Command-R to run or Command-U to test. Regenerate the included project with `xcodegen generate --spec iPad/project.yml` after changing the project manifest.

See [building and testing](docs/BUILDING.md) and the [iPad guide](iPad/README.md). Mac builds are ad-hoc signed for local development. Device builds and distribution use your own signing configuration; see [signing your own builds](docs/SIGNING_SETUP.md).

## Editing and import

Buffers support Plain Text, JSON, Markdown, Python, Shell, Swift, CSV, TSV, YAML, SQL, HTML, JavaScript, CSS, TypeScript, TOML, XML, Log, Diff/Patch, INI, JSON Lines, JSX and TSX. Open / Import (Command-O) and file drops create new buffers without modifying the original file. DOCX, PDF and RTF imports extract plain text; PDFs need extractable text. SVG, XSD and XSL open as XML, and GeoJSON and Jupyter notebooks open as JSON source.

Use Command-F for Find, Option-Command-F for Find and Replace, and Command-P to switch buffers. The editor supports Undo/Redo, line numbers, spelling, configurable fonts and themes, and structural blocks. HTML and CSV/TSV previews are read-only. JetBrains Mono and Source Code Pro are bundled with their licenses; other installed monospaced fonts can also be selected.

Unpinning removes a Quick Access shortcut without deleting the buffer. Delete moves a buffer to Recently Deleted. Settings provides appearance, editor, connection and storage controls. On Mac, the default global shortcut is Control-Option-Space.

## AI and transfers

Optional AI assistance supports Apple on-device models and user-supplied OpenAI, Claude, Gemini and Grok API keys. ChatGPT plan sign-in is experimental and requires account eligibility and granted permissions. Provider availability and billing depend on your own account. No keys, tokens or shared client credentials are included.

Credentials are stored in the local Keychain. Review the selected context and provider before sending text. Each buffer retains its completed provider conversation; changing an account does not automatically clear that history. API requests can incur charges. GitHub repository and Gist transfers require your own tokens and an explicit destination; secret Gists are accessible to anyone with their link.

## Storage

On Mac, local buffers live under `~/Library/Application Support/PlainThings/`; iPad uses its app container. Export writes readable text. Local encryption is opt-in, and local version history requires encryption. Keep recovery keys separately from the library. Backups and exported text are not automatically encrypted.

[Encrypted iCloud Drive sync](docs/ICLOUD_SYNC.md) starts off and uses a folder you select plus a separate pairing key. Local saving and cloud delivery are reported separately. Provider credentials and AI transcripts are excluded from buffer sync.

## License

Plain Things is open source under the [MIT License](LICENSE). The bundled fonts remain under the SIL Open Font License 1.1; see [third-party notices](THIRD_PARTY_NOTICES.md).

See [publishing source safely](docs/PUBLISHING.md) for commit/push hooks, the GitHub safety workflow and local-only configuration.
