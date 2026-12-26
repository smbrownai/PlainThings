# Encrypted iCloud Drive sync

Stage 3 adds optional sync to Plain Things for Mac 1.10.0 (28) and iPad 1.2 (3). Both apps still save locally first. With sync off, neither app needs iCloud or the other device. There is no automatic migration. The apps use a folder you select in iCloud Drive. You do not need to move the local library.

## Pair the devices

1. Back up both libraries independently. For a first trial, use test libraries. Sync includes **every active buffer**. Enable local encryption separately on each device if you want the local files protected.
2. Create a new, empty, private folder in iCloud Drive that both devices can access. Choose it under iCloud Drive in Finder or Files. An On My iPad folder will stay local. Other providers may have different delivery behavior.
3. On the first device, open **Storage → Encrypted iCloud Drive sync → Set Up Sync**. Save the entire PTS1 key in a password manager, separately from the folder and your library recovery key. Confirm you saved it and choose the empty folder.
4. Wait for a successful check and for the folder contents to appear on the other device. There should be a PlainThings.ptsync marker and a .ptdevice file for the first populated library. Download the folder if needed.
5. On the other device, choose **Storage → Join Existing Sync**, enter the saved key and select the same folder. Leave both apps open and unlocked. Use **Sync Now** after delivery to check both libraries.

Choose **Copy Sync Key** during setup and paste it into your password manager on the same device within 60 seconds, before connecting. Clipboard managers may retain copies. Storage does not show the key again after pairing. You’ll need the saved key to connect another device or reconnect after disconnecting.

Each device merges buffers by their internal IDs. Two independent buffers with matching titles remain separate. A check confirms local processing. It cannot confirm that iCloud has delivered the latest files to another device. The apps check about every 20 seconds while open and able to sync. A lock, unsaved changes or a busy library can defer a pass.

## Reading the bottom bar

Starting with Mac 1.10.4 (32) and iPad 1.2.3 (6), **Saved locally** describes only the selected buffer on this device. The adjacent sync label is shown when paired. It updates at sync checks, so an upload can finish before the label changes.

| Label | Meaning |
|---|---|
| Checking sync… | The first check since launch or pairing is still outstanding. |
| Sync pending | The current buffer has changes awaiting sync or the folder needs to download. |
| Upload pending | The encrypted snapshot is in the folder and upload confirmation is pending. |
| iCloud synced | iCloud Drive reported an upload for the snapshot containing this version of the buffer. Another device may still need to download and open it. |
| Synced to folder | The snapshot was saved in a folder without iCloud upload information. |
| Sync paused | Sync is paused on this device. |
| Sync failed | Check Storage for details and retry. |

The counts cover the full text of the selected buffer. Lines include the last editing line, so an empty buffer has one line. Wrapping does not add lines. Words follow system word boundaries. Characters include spaces and line breaks, and a combined emoji counts as one character. Size measures UTF-8 text before encryption. Both apps use decimal units, with 1 KB equal to 1,000 bytes and 1 MB equal to 1,000,000 bytes. KB and MB are rounded to one decimal place.

## Quick Access upgrade

Mac 1.10.2 (30) and iPad 1.2.2 (5) add the ordered Quick Access list to encrypted sync. Quit the older Mac app, open the updated Mac app, check the top bar and choose **Storage → Sync Now**. Install the iPad update over the existing app and run **Sync Now** after delivery. Keep your current folder and pairing.

The first updated Mac publishes its existing top bar. The iPad replaces its previous pins with that list, including an intentionally empty list. This also clears any iPad-only pins from the initial list. The buffers themselves remain available. After the first sync, changes to pins and order travel both ways, even without a text edit. A simultaneous offline reorder resolves to one shared ordering. Hiding the bar and selecting a buffer remain device preferences.

## When the iPad is waiting for a download

In Files, open the selected iCloud Drive folder. Check for PlainThings.ptsync and the Mac’s .ptdevice file. Touch and hold each file and choose **Keep Downloaded** if available. If either file is absent, check the same folder in Finder and confirm that the Mac completed a sync check. Keep the existing folder and key.

Starting with iPad 1.2.1 (4), initial pairing checks again every two seconds for about a minute while the verification file is pending. After a timeout, select the same folder again under **Join Existing Sync**. If **Sync Now** is visible, pairing has already completed. Tap it after the files finish downloading. No disconnect is required.

## What changes

- Titles, text, language and ordered Quick Access pins travel with buffer identifiers and merge information. Conversation history, credentials, GitHub bindings, other settings and version archives stay local. Text already inserted into a buffer travels like any other text.
- Concurrent divergent edits preserve both texts. Look for a buffer ending in **(conflict copy)**. Compare both before deleting either. A simultaneous edit survives a deletion.
- Deleting a synced buffer moves unchanged copies to Recently Deleted on connected peers after delivery. Restore locally to sync it back. Emptying Recently Deleted is local. Sync does not upload the contents of the trash.
- **Pause** keeps the pairing. Local changes, including deletions, can propagate when you resume. **Disconnect** removes this installation's connection and stored sync key, leaving its local library, other devices and encrypted folder intact. Rejoining performs a fresh merge. A disconnected deletion does not instruct other devices to delete a buffer.

## Privacy and recovery

The apps encrypt and authenticate each snapshot before writing it. The random 256-bit sync key is kept in each paired device's Keychain. AES-GCM authentication binds the encrypted data to the sync key identity and file name. File names include random writer IDs. File counts, sizes and update timing are visible to the storage provider. Anyone with the folder and key can read and modify the synced library. Keep both private.

Each installation writes one complete encrypted snapshot. Old devices, file versions and backups may retain past content. Disconnecting does not revoke a copied key or securely erase remote copies. If you lose the key or need to replace it, verify the local libraries, disconnect each device, set up a new folder with a fresh key and join the others. The old folder remains. Keep independent backups.

If a check fails, continue working locally. Check the folder, network, free space and download status. Keep unrelated files out of the folder. Avoid renaming, editing or removing the marker or device files. A wrong key, damaged snapshot, missing expected device snapshot or unresolved provider conflict can stop sync. Preserve the folder before troubleshooting. The limits are 128 MiB per encrypted snapshot and 384 MiB across snapshots. A new pairing adds a new writer. When necessary, reconcile the local copies and start a fresh folder.

## Development verification

The shared tests cover encrypted round trips, wrong keys, damaged data, stale writes, interrupted receipts and offline conflicts. App tests exercise separate temporary libraries, pause, disconnect, deletion and rejoining with local trash. The iPad simulator reads a Mac-generated encrypted fixture, updates it in an encrypted local library and locks and unlocks. A Mac test reads the returned iPad snapshot. The fixtures contain synthetic data and a test-only key.

Live iCloud transport and persistence of folder access on hardware still need a paired-device trial. Use a disposable folder and synthetic buffers. Verify delivery both ways, quit and reopen both apps, edit on both while offline, reconnect and compare both texts. Check deletion, restoration, pause, disconnect and independent reopening before using personal data. Do not run two Mac versions against the same library at once.
