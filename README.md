# PasteTron

[![CI](https://github.com/amatos/PasteTron/actions/workflows/ci.yml/badge.svg?event=pull_request)](https://github.com/amatos/PasteTron/actions/workflows/ci.yml)

An open source clipboard manager for macOS. It lives in the menu bar, the Dock or both, and keeps a searchable history of what you copy.

**Status:** early development. The free version for the Mac is on the [releases page](https://github.com/amatos/PasteTron/releases/latest). PasteTron records text, rich text, links, colors and images, and shows them in a searchable side panel or window. A global shortcut, Control-Command-V by default, opens it from any app. See [docs/DESIGN.md](docs/DESIGN.md) for the full requirements and technical decisions, and the [milestones](https://github.com/amatos/Pastetron/milestones) for what comes next.

## Features

- Local history of copied text, rich text, links, colors and images, without duplicates
- Search, also for the text in images, and a global shortcut to open the history
- Remove single items, bring the last one back with Command-Z for up to a minute, or clear the whole history in Settings
- A side panel or a standalone window, whichever you prefer
- An icon in the menu bar, which is the default, in the Dock, or in both
- Optional iCloud sync in the App Store release, which keeps the same history on all your devices
- Automatic update checks in the free version, if you turn them on. A dot on the menu bar icon shows that an update is waiting, and nothing is installed without asking.

### Privacy

Clipboard history is sensitive, so the defaults are cautious:

- History is kept locally for 24 hours unless you choose to keep it longer. It is left out of Time Machine backups, so they don't keep it any longer.
- iCloud sync is off until you turn it on. See [iCloud sync](#icloud-sync) for what it changes.
- If your history can't be read, items may stay longer than the limits allow. PasteTron then shows a notice above the list. It also does if history can't be saved, and tries again every minute.
- Items that apps mark as concealed or transient, as password managers can do, are never recorded.
- You can choose apps to ignore. The built-in macOS password apps are ignored from the start.

The [privacy policy](PRIVACY_POLICY/POLICY-en.md) says who your data belongs to and where it is stored. The apps include it too.

### If history can't be opened

If PasteTron can't open its history on the Mac, you can start over with an empty history. PasteTron then moves the old history into a folder named "Damaged History", followed by the date and time, and shows you where it is. The history limits don't apply to that folder, so it stays until you delete it. It can hold sensitive things that you copied.

The folder is in `~/Library/Containers/cc.matos.Pastetron/Data/Library/Application Support`. Builds with another bundle ID use their own folder, and the message in PasteTron shows the full path. Deleting the folder can't be undone: once you empty the Trash or run the command, your old history is gone.

**In Finder:**

1. Choose Go > Go to Folder, paste the path above and press Return. While PasteTron's message is open, you can click "Show in Finder" instead.
2. Move the folder whose name starts with "Damaged History" to the Trash.
3. Empty the Trash.

**In Terminal:** click "Copy Command" in PasteTron's message, paste the command in Terminal and press Return. Once the message is closed, follow these steps:

1. List the folders:

   ```sh
   ls -d ~/Library/Containers/cc.matos.Pastetron/Data/Library/Application\ Support/Damaged\ History*
   ```

2. Delete one, using its full name from the list:

   ```sh
   rm -r ~/Library/Containers/cc.matos.Pastetron/Data/Library/Application\ Support/"Damaged History <date>"
   ```

macOS may ask whether Terminal can access data from other apps. Allow it, or use Finder instead.

### iCloud sync

iCloud sync is part of the App Store release of PasteTron, which is not released yet. The free version on GitHub does not include it. If you build PasteTron yourself, you can [enable sync in your own build](#enable-icloud-sync-in-your-build), which needs a paid Apple Developer Program membership.

Turn sync on in Settings on each Mac. An iOS app that shows the synced history is [in development](https://github.com/amatos/Pastetron/issues/46).

- **Everything syncs.** Your whole history is stored in your iCloud account, and counts toward your iCloud storage. Removing an item or clearing the history on a Mac removes the items from all your synced devices.
- **Items show where they came from.** The name and color of the source app sync too, so a Mac without that app can still show and find them. Images sync with a small preview and their dimensions. Items synced by versions before 0.7.0 don't have these details.
- **The limits are shared.** All synced Mac computers keep history for the same time and up to the same total size. If a Mac joins with different limits, you choose which ones to use. Items over the limits are deleted only while iCloud can be reached.
- **Text recognition is shared.** PasteTron recognizes text in images on each Mac, so that search finds them. Turn this off in Settings for all your Mac computers, or for a single image with "Searchable text" below it. Both choices sync, and turning either off deletes the recognized text. The recognized text itself doesn't sync.
- **Other settings stay separate.** This includes the ignored apps list, so check it on each Mac.
- **Universal Clipboard can get around ignored apps.** Something you copy from an ignored app on one Mac can reach another Mac through Universal Clipboard. That Mac doesn't know which app it came from, so it could record it and sync it to all your devices. To prevent this, turn off "Record copies from other devices" in Settings. PasteTron suggests this when you turn sync on. Copies from your iPhone and iPad are then not recorded either.
- **Changes arrive when you look.** PasteTron asks iCloud for changes when you open history and every 15 seconds while it is open, and every five minutes otherwise. Large images take longer.
- **Turning sync off keeps your history.** Each Mac keeps its own copy. Items that you removed without a connection can still be in iCloud. PasteTron tells you about them, and removes them when you turn sync on again on the same Mac. You can also delete the copy in iCloud, which turns sync off on all your devices. Mac computers then keep their copies, while iPhone and iPad devices erase theirs.
- **Switching to the free version pauses sync.** If sync was on, it continues when you open the App Store release again. Items that you removed one by one in the meantime are then also removed from your other devices. If you cleared the history, or the free version removed items because of its limits, those items stay in iCloud and on your other devices, and come back to this Mac if the shared limits allow it. They come back as they are in iCloud, without changes to "Searchable text" that you made in the free version. Only the App Store release can delete history from iCloud. The shared limits apply again, which can delete items from this Mac. To stop syncing for good, turn sync off before you switch.
- **Deleting PasteTron's data in System Settings deletes it everywhere.** Each synced device then turns sync off and deletes its own history too. The same happens if you reset the encrypted data in your iCloud account. To keep the history on your Mac computers, use "Delete Data from iCloud" in PasteTron instead.
- **Losing access to iCloud turns sync off.** This happens if you sign out, change your iCloud account, or turn iCloud off for PasteTron in System Settings. This Mac keeps its history, and you can turn sync on again later. PasteTron shows the steps to get access back, with a button that opens System Settings.

### iOS app

The iOS app is [in development](https://github.com/amatos/Pastetron/issues/46) and not released yet. It shows the history that your Mac computers sync through iCloud, on an iPhone or iPad with iOS 27 or later. At least one Mac must have sync turned on.

- **It doesn't record what you copy on the device**, because iOS doesn't let apps watch the clipboard in the background. You can add entries by hand, by writing or pasting them.
- **Tap an item to copy it.** Large images and formatting are downloaded when you need them. What you copy stays on the device, unless you turn on "Share Copies with Other Devices" in the app's settings.
- **Sharing copies uses Universal Clipboard.** The setting only affects copies made in PasteTron on that device. If a Mac has "Record copies from other devices" turned on, it can record the copy again. The item then moves to the top on all devices, and shows the app that was in front on that Mac as its source. To prevent this, turn that setting off on the Mac.
- **Removing an item removes it from all your devices.** Without a connection, removed items and added entries wait on the device until you open the app with a connection.
- **The copy on the device is protected.** It can't be read while the device is locked, and is left out of device backups. The app needs a device passcode for this. It can also lock itself with Face ID, Touch ID or the passcode as soon as you leave it.
- **The copy is erased** if the history is deleted from iCloud, or if you sign out, change your iCloud account or turn iCloud off for PasteTron.

## Requirements

- macOS 26 or later

## Build it yourself

### Build requirements

- macOS 26 or later, in a version that your Xcode supports. Xcode 27.3 needs macOS 26.6.
- Xcode 27

### App signature

The project is set up with the maintainer's signing team, so choose one of these two ways to sign your own build. Both put the app in `build/Build/Products/Release/Pastetron.app`.

#### Signed locally

No Apple Developer account needed:

```sh
make build-local
```

iCloud sync does not work in a locally signed build, because it needs a developer team. To use sync, sign with your own team and [enable it](#enable-icloud-sync-in-your-build).

#### Signed with your own team

Create a file named `Local.xcconfig` next to `Signing.xcconfig`, with your own team ID, bundle ID and iCloud container:

```text
DEVELOPMENT_TEAM = YOURTEAMID
APP_BUNDLE_IDENTIFIER = com.example.Pastetron
ICLOUD_CONTAINER_IDENTIFIER = iCloud.com.example.Pastetron
```

Then build:

```sh
make build
```

Git ignores `Local.xcconfig`, and Xcode uses its values too.

#### Enable iCloud sync in your build

You need a paid [Apple Developer Program](https://developer.apple.com/programs/) membership, because Apple doesn't offer iCloud access to free accounts. Your build uses its own iCloud container, so it can't sync with the App Store release.

1. Create `Local.xcconfig` as described above. The bundle ID and the iCloud container must be your own.
2. In [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list), register an iCloud container with the ID from `ICLOUD_CONTAINER_IDENTIFIER`.
3. Register an App ID with the bundle ID from `APP_BUNDLE_IDENTIFIER`. Turn on Push Notifications and iCloud with CloudKit support for it, and assign the container to it.
4. Sign in to Xcode with your developer account. Open `Pastetron.xcodeproj`, choose the `Pastetron` scheme and My Mac, then build once. Xcode then creates the provisioning profile. If it asks to register your Mac, allow it.
5. Run `make build`, and open the app from `build/Build/Products/Release`.
6. Turn on "Sync history with iCloud" in the settings of PasteTron. If they say that iCloud sync requires the App Store release, the app was signed without iCloud access, for example with `make build-local`.

To sync several Mac computers, repeat steps 4 to 6 on each one with the same `Local.xcconfig` and the same iCloud account. These builds use the development environment of your container, so you don't have to deploy a schema.

### Release build

Only for the maintainer. These builds use the production iCloud environment, except for the free version, which has no iCloud access. None of these commands makes anything public. Publishing the draft release does.

| Command | Builds | Result |
| --- | --- | --- |
| `make release-free` | The free Mac app for GitHub, notarized | `build/free/Pastetron.zip` |
| `make release-paid` | The Mac and iOS apps for the App Store | Uploaded to App Store Connect with notes for TestFlight, but not submitted for review |

1. For `make release-free`, store the credentials for notarization in the keychain, once: `xcrun notarytool store-credentials Pastetron`. Never put them in the repository.
2. For `make release-paid`, sign in to Xcode with an account that can upload to App Store Connect. The app also needs a record there, for both platforms. Then set up the [TestFlight notes](#testflight-notes).
3. If the iCloud schema changed, compare the development and production schemas with `xcrun cktool export-schema`, then deploy it in the CloudKit Console. **This can't be undone**, and a release with sync can't sync without it.
4. Run the command. If Xcode says that a certificate or provisioning profile is missing, add `EXPORT_FLAGS=-allowProvisioningUpdates`.

To only build, use `make package-free`, which doesn't notarize, or `make archive-paid`, which doesn't upload. `make archive-paid` stops if the Mac app contains anything from Sparkle, which the App Store doesn't allow.

To give both versions the same build number, build them together with `make release-free release-paid`. If the free version fails, nothing is uploaded to App Store Connect.

#### TestFlight notes

After the upload, `make release-paid` uses [fastlane](https://fastlane.tools) to fill in "What to Test" for the Mac and iOS builds. It waits until Apple has processed them, and doesn't give them to testers itself.

1. Install fastlane.
2. In App Store Connect, under Users and Access > Integrations, create a team key for the App Store Connect API with the App Manager role. Download the key, which is only possible once.
3. Store the key for fastlane, once, with your own IDs. Never put it in the repository.

   ```sh
   mkdir -p -m 700 ~/.appstoreconnect
   (umask 077; jq -n --arg key_id KEY_ID --arg issuer_id ISSUER_ID --rawfile key AuthKey_KEY_ID.p8 '$ARGS.named' > ~/.appstoreconnect/fastlane.json)
   ```

   To store it elsewhere, set `APP_STORE_CONNECT_API_KEY_PATH`.
4. Before each build of a new version, add a section for it to `TESTFLIGHT_NOTES.md`. Apple allows 4,000 bytes, and fastlane cuts off the rest.

`make release-paid` stops before the upload if fastlane, the key or the section is missing. If only the notes fail after the upload, run `make testflight-notes`. It uses the archives in `build/paid`, so it doesn't build or upload again.

#### Update feed

The free version updates itself with [Sparkle](https://sparkle-project.org). The feed is at <https://pastetron.matos.cc/appcast.xml>, on GitHub Pages. When a release is published, the `Pages` workflow copies the `appcast.xml` of the latest release there. Until the first one, it serves the empty feed in `site/`.

1. Create the key that signs the updates, once: `build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys`. It stores the private key in the keychain and prints the public one. Back up the private key, and never put it in the repository.
2. `make draft-release` creates the feed and attaches it to the release. To only create it, run `make appcast` after `make release-free`. It writes `build/free/updates/appcast.xml`, with the notes for the version from `RELEASE_NOTES.md`.

#### Release on GitHub

A release starts as a draft, which only people with write access to the repository can see. This needs the [GitHub CLI](https://cli.github.com).

1. Add a section for the version to `RELEASE_NOTES.md` before the build. It becomes the text of the release.
2. Run `make release-free`.
3. Tag the commit that the app was built from with its version and its build number, such as `v0.8.1` and `build-20270101.70304`, and push both tags.
4. Run `make draft-release`. It attaches `build/free/Pastetron.zip` and the update feed to a new draft release, and stops if the app isn't notarized, the tags are missing or don't match, or the version already has a release.
5. Check the draft, then publish it with `gh release edit v0.8.3 --draft=false --latest`, using its own version. This makes the app public and updates the feed, so installed copies offer the new version.

GitHub adds the source code of the tag by itself.

### Build number

The Makefile sets the build number to the date and time in UTC, such as `20261230.142145`. Zeros at the start of the time are left out, because App Store Connect drops them too: 00:21:45 becomes `2145`. Builds made directly in Xcode show the number in the project instead.

### Other commands

- `make test` runs the tests of the Mac app, signed locally. Some tests open windows and need the focus, so don't use the Mac until they finish.
- `make build-free-local` builds the free version of the Mac app with Sparkle, signed locally and without the hardened runtime. The app is in `build/free-local/Pastetron.xcarchive/Products/Applications`. It uses the same history and settings as an installed PasteTron.
- `make build-ios` and `make test-ios` build and test the iOS app in the simulator. These builds are signed locally, so they can't use iCloud. For that, run the `PastetroniOS` scheme from Xcode on a device. The tests use an iPhone 17 with iOS 27.0. To use another one, add for example `IOS_SIMULATOR='platform=iOS Simulator,name=iPhone Air'`.
- `make clean` deletes the `build` folder.

### Commit checks

Git hooks check the formatting of Swift and Markdown files, the syntax of configuration files, and that no secrets are committed. To turn them on, install [pre-commit](https://pre-commit.com) and run this once per clone:

```sh
pre-commit install
```

- `pre-commit run --all-files` checks everything, not only what you commit.
- `swift format -i <file>` fixes most Swift findings.

## Project layout

- `Pastetron/`: the Mac app (SwiftUI, Swift 6)
- `PastetronFree/`: updates with Sparkle, only in the free version of the Mac app
- `PastetroniOS/`: the iOS app
- `Shared/`: code that belongs to both apps
- `site/`: the files on <https://pastetron.matos.cc>
- `PRIVACY_POLICY/`: the privacy policy, which both apps include, with one file per language
- `PastetronTests/` and `PastetroniOSTests/`: unit tests (Swift Testing). The Mac tests also cover `Shared/`.

All folders except `site/` are synchronized with the Xcode project, so files added on disk join the matching target automatically.

## Continuous integration

Each pull request builds and tests only the apps that it affects, and the two apps run in parallel:

| Changed files | Mac app | iOS app |
| --- | --- | --- |
| `Pastetron/`, `PastetronTests/`, `Pastetron.entitlements`, `PastetronFree/`, `PastetronFree.entitlements`, `PastetronFree-Info.plist`, `ExportOptions.plist` | Yes | No |
| `PastetroniOS/`, `PastetroniOSTests/`, `PastetroniOS.entitlements` | No | Yes |
| Markdown files in the top folder, `docs/`, `site/`, `LICENSE` | No | No |
| Anything else, such as `Shared/`, `PRIVACY_POLICY/` or the Xcode project | Yes | Yes |

The `Lint` job always runs the [commit checks](#commit-checks), except for the search for secrets, which GitHub does itself.

The `Build and test` check sums up the result, and `main` requires it. The filters are in `.github/workflows/ci.yml`. If one app starts to use files from a folder that its filter ignores, update the filter.

CI runs only on pull requests, not again after a merge. `main` accepts a pull request only when its branch is up to date and `Build and test` has passed, so a second run on `main` would test the same files again. The badge at the top therefore shows the latest pull request run, which can fail while `main` is fine.

## Contributing

PasteTron is built around my own preferences for what a clipboard manager should do. Input is welcome, whether as suggestions, ideas, thoughts or pull requests.

## Use of AI

AI agents are used for some of the research and code review. Code review uses [ponytail](https://github.com/DietrichGebert/ponytail) by Dietrich Gebert.

## License

PasteTron is available under the [MIT License](LICENSE).

PasteTron uses [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) by Sindre Sorhus, also under the MIT License. The app includes its [license](Pastetron/ThirdPartyLicenses.txt). The free version also uses [Sparkle](https://sparkle-project.org) to update itself, and includes its [license](PastetronFree/SparkleLicense.txt).

The PasteTron license does not cover the PasteTron name or icon. If you distribute a modified version, give it your own name and icon.

## Trademarks

Other product and company names mentioned in PasteTron may be trademarks of their respective owners. PasteTron is an independent app, with no affiliation with or endorsement from them.
