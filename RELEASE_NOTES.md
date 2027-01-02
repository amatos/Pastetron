# Release notes

## PasteTron 0.8.5

### Changed

- **Clearing history in the free version only affects this Mac.** If iCloud sync was on in the App Store release, "Clear Local History" keeps the items in iCloud and on your other devices. They come back to this Mac when you open the App Store release again. Deleting history from iCloud requires the App Store release.

### Improved

- **The button for clearing history says what it clears.** In the App Store release, it is "Clear History on All Devices" while sync is on, and "Clear Local History" while it is off.
- **More short color codes are recognized.** Codes with three equal digits, such as `#000` and `#333`, now show a swatch. Codes such as `#123` still count as text, because they are often issue numbers.

### Fixed

- **Clearing history on all devices no longer misses items.** The button is off until everything from iCloud has arrived on this Mac. Before, items that arrived later came back on all devices.

### Requirements

macOS 26 or later

## PasteTron 0.8.4

### Improved

- **Updates are easier to notice in the free version.** When PasteTron finds an update in the background, its menu bar icon now shows a dot, and "Check for Updates…" has a badge. Before, the update window could open behind other windows, where it was easy to miss.

### Requirements

macOS 26 or later

## PasteTron 0.8.3

This is the first public release of the free version.

### Added

- **Updates in the free version.** PasteTron can now update itself. Choose "Check for Updates…" from its menu, or turn on automatic checks in Settings. It never installs an update without asking.

### Requirements

macOS 26 or later

## PasteTron 0.8.2

### Improved

- **The free version says when sync is paused.** If iCloud sync was on in the App Store release, the settings of the free version now explain what happens when you go back. "Clear History" also says that the items will be removed from your other devices then.

### Fixed

- **Switching to the free version no longer removes items from your other devices.** If iCloud sync was on, old items that the free version removed because of its limits also disappeared from your other devices once you opened the App Store release again. Now they stay there.

### Requirements

macOS 26 or later

## PasteTron 0.8.1

### Improved

- **Clearer message about iCloud sync in the free version.** Its settings now say that iCloud sync requires the App Store release of PasteTron.

### Requirements

macOS 26 or later

## PasteTron 0.8.0

### Added

- **Undo removing an item.** Press Command-Z in the history on the Mac to bring back the last item you removed, for up to a minute.
- **Clear the whole history.** A new button in the Mac settings removes all items. With iCloud sync on, this also removes them from iCloud and your other devices.
- **Help with deleting an old history.** If PasteTron can't open its history and you start with an empty one, it now shows where the old history is and how to delete it.

### Improved

- **iCloud sync is out of beta.** It is only available in the App Store release of PasteTron.

### Requirements

macOS 26 or later

## PasteTron 0.7.5

### Improved

- **Clearer messages when history can't be opened, read or saved.** PasteTron says what is wrong in plain words, and shows the system's text only if it helps, such as for a full disk.
- **Clearer wording when you turn iCloud sync off.** The dialog now uses the same words as its buttons.

### Requirements

macOS 26 or later

## PasteTron 0.7.4

### Improved

- **Searching a long history is faster.** The arrow keys, Return and Delete no longer repeat the whole search.

### Requirements

macOS 26 or later

## PasteTron 0.7.3

### Added

- **Share copies from an iPhone or iPad.** A new setting in the iPhone and iPad app lets what you copy in PasteTron reach your other devices through Universal Clipboard. It is off by default.

### Requirements

macOS 26 or later

## PasteTron 0.7.2

### Added

- **A privacy policy.** Open it from the app menu or the menu of the menu bar icon, or in Settings on an iPhone or iPad. It works offline and links to the latest version.

### Requirements

macOS 26 or later

## PasteTron 0.7.1

There was no public 0.7.0, so this lists everything since 0.6.5.

### Added

- **Choose where PasteTron shows its icon**: in the menu bar, the Dock or both. The menu bar stays the default.
- **Colors.** Copied color codes, such as hex or `rgb(…)`, show a swatch and can be found by searching for "color".
- **Synced items show where they came from**, also on a Mac without the source app. This doesn't change items that synced before.

### Improved

- **PasteTron tells you when history can't be read or saved**, and tries again every minute. If the history can't be opened at launch, you can start over and keep the old file.
- **History is left out of Time Machine backups.** Backups made before this version still contain it.
- **Items removed without a connection stay removed** if you turn sync off and on again on the same Mac.
- **Keys pressed while history opens** are no longer lost.

### Requirements

macOS 26 or later

## PasteTron 0.6.5

### Changed

- **PasteTron now runs on macOS 26**, not only on macOS 27.

### Requirements

macOS 26 or later

## PasteTron 0.6.2

### Improved

- **Help when PasteTron can't use iCloud.** Settings now shows the steps to turn on iCloud for PasteTron, with a button that opens System Settings.
- **Deleting data from iCloud changes nothing if iCloud is not available.** PasteTron now checks this first.

### Changed

- **The name is now written PasteTron**, with a capital T. Your history, settings and synced data stay as they are.

### Requirements

macOS 27

## Pastetron 0.6.1

This version adds iCloud sync, so you can have the same clipboard history on all your Macs. There was no public 0.6.0.

### New: iCloud sync (beta)

Sync is off by default. Turn it on in Settings on each Mac.

- **The whole history syncs**, including images. Removing an item removes it from all synced Macs.
- **New items arrive when you look.** Pastetron asks iCloud for changes when you open history, every 15 seconds while it is open, and every five minutes otherwise.
- **It works offline.** Changes are sent once you are connected again. If two Macs changed the same item, the latest change wins.
- **All synced Macs share the age and size limits.** If a Mac joins with different limits, you choose which ones to use.
- **The content is encrypted in iCloud**, and so are its type, source app and date. The shared limits and a random ID for each item are not.
- **Turning sync off keeps your history.** "Delete Data from iCloud" removes the copy in iCloud and turns sync off on all your Macs, which keep their own copies.

Good to know:

- **Deleting Pastetron's data in System Settings also deletes the history on every synced Mac.** The same happens if you reset the encrypted data in your iCloud account. To keep your history, use "Delete Data from iCloud" in Pastetron instead.
- **Ignored apps don't sync**, so check the list on each Mac.
- **Universal Clipboard can get around ignored apps.** A copy from an ignored app on one Mac can reach another Mac, which could record and sync it. To prevent this, turn off "Record copies from other devices" in Settings.
- **Sync is in beta** because it has not been tested between two physical Macs yet.

### Also new

- A setting for whether Pastetron records copies from your other devices.
- An About window, and a header and footer in the side panel.

### Changed

- History now takes up to 250 MB by default instead of 1 GB. You can choose up to 5 GB in Settings.

### Requirements

macOS 27
