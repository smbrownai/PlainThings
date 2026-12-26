# Plain Things for iPad

Open `PlainThingsPad.xcodeproj`, choose the PlainThingsPad scheme, and select an iPad simulator to build or test. The project shares PlainThingsCore and portable presentation/storage components with the Mac app.

The gear button or Command-comma opens Settings. Use the sidebar or Quick Access to switch buffers; Command-P opens the switcher. Editing includes Find/Replace, spelling, line numbers, blocks, fonts, JSON formatting, Markdown, HTML and CSV/TSV previews. Open / Import uses Command-O; exports contain the current text only.

Local encryption, recovery, version history and [encrypted iCloud Drive sync](../docs/ICLOUD_SYNC.md) are configured in Storage. Connections stores your own credentials in the iPad Keychain. Provider eligibility and charges depend on your accounts.

See [building and testing](../docs/BUILDING.md) for simulator commands and [signing](../docs/SIGNING_SETUP.md) for physical-device builds. Copy `Development.example.plist` to the ignored `Development.plist` and supply your own team ID before running `./build-device.sh`. No device packages or signing credentials are included.

Regenerate the project from the repository root with `xcodegen generate --spec iPad/project.yml` after changing the manifest.
