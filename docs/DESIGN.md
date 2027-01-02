# PasteTron design

What PasteTron does and why it is built this way. Open work is tracked in
[issues](https://github.com/amatos/Pastetron/issues) and
[milestones](https://github.com/amatos/Pastetron/milestones), and [RELEASE_NOTES.md](../RELEASE_NOTES.md) lists what
each version changed since v0.6.1. When a decision changes, update it here.

## Requirements

1. **Side panel or window.** The user chooses in settings whether history opens in a side panel or a
   standalone window. Both show the same history and open from the menu bar icon or the Dock icon.
   - Side panel: slides in from a screen edge without taking focus from the current app. The edge
     is selectable, left or right, and defaults to right. The corners facing away from that edge are
     rounded. A header shows the app's name, which opens the About window when clicked. A footer shows
     the version and a settings button.
   - Standalone window: a normal window. It opens in front of other apps' windows, and closes with Esc
     or when an item is chosen, which returns the user to the app they were in.
   - Clicking the menu bar icon shows the history. Clicking it again closes it. If the window is open
     behind another app, clicking brings it to the front instead.
   - Right-clicking or Control-clicking the icon opens a menu with Show History, Settings, About,
     Privacy Policy and Quit.
   - The user chooses in settings whether the app shows its icon in the menu bar, the Dock or both. The
     default is the menu bar. The change applies right away. Clicking the Dock icon shows the history, and
     the app's own menus hold Settings, About, Privacy Policy and Quit. Clicking it also activates the app,
     so closing the side panel then returns the user to the app they were in.
2. **Ignored apps.** Users can select apps whose copies are never recorded. The list comes
   pre-populated with the built-in macOS password tools, which are on by default and removable:
   - Passwords (`com.apple.Passwords`)
   - Passwords menu bar item (`com.apple.Passwords.MenuBarExtra`)
   - Keychain Access (`com.apple.keychainaccess`)
3. **Skip concealed and transient items.** Copies marked `org.nspasteboard.ConcealedType` or
   `org.nspasteboard.TransientType` are never recorded, whichever app they come from.
4. **Content types.** Text, rich text, links, images and colors.
   - A copy that contains both text and an image is recorded as text, unless the text is only the
     image's address.
   - Copied files are not recorded or synced, neither their content nor a reference to them. The app is a
     clipboard history, not a tool for general synchronization.
   - A color is text that contains only a color code ([issue #58](https://github.com/amatos/Pastetron/issues/58)).
     The item shows a swatch next to the text, which stays as it is. Color objects, which hold no text, are not
     recorded for now ([issue #97](https://github.com/amatos/Pastetron/issues/97)).
   - These codes count: hex with 6 or 8 digits, hex with 3 digits if at least one is a letter or all are the same,
     `rgb(…)`, `rgba(…)`, `hsl(…)`, `hsla(…)` and `oklch(…)`. With 8 digits, the opacity comes last, as in CSS.
     Grays such as `#333` count, but `#123` does not, because it is more likely an issue number
     ([issue #71](https://github.com/amatos/Pastetron/issues/71)).
   - Colors sync as text, without a new iCloud field. Each device works out the swatch itself.
5. **Age limit.** History is kept for 24 hours by default. Keeping it longer is opt-in, because
   clipboard history is sensitive. Configurable in the settings window.
   - After opting in, the user chooses 7, 14, 30, 90, 180 or 365 days, with 30 preselected.
   - Turning longer history off deletes items older than 24 hours, after a confirmation. So does choosing a
     shorter period, for items older than that. While history syncs, the confirmation says that the items are
     deleted on all synced devices. Automated tests click through this in the real settings view
     ([issue #16](https://github.com/amatos/Pastetron/issues/16)).
6. **Copy from history.** Choosing an item makes it the current clipboard item. The app does not
   record its own copy as a new entry.
7. **Clipboard permission.** On first run, the app explains why it needs to read the clipboard
   before macOS asks. If access is denied, the app says so, records nothing, and tells the user how
   to allow it in System Settings.
8. **Remove an item.** Users can remove a single item from history, with the Delete key or the
   item's context menu, in both the side panel and the window.
   - On the Mac, Command-Z in the history brings back the last item that the user removed
     ([issue #92](https://github.com/amatos/Pastetron/issues/92)). Only one item, and not what PasteTron or
     another device removed. While the search field has the focus, Command-Z undoes typing first.
   - The removed item is kept in memory only, and forgotten after a minute or when the app quits.
   - The item comes back with its original date and source, but a new sync ID, so the deletion that other
     devices may already know stays valid. If the same content was copied again, no duplicate is made and the
     newest date stays. The limits still apply.
   - The iOS app has no undo, because it may hold only a preview of the item.
   - A button in the history settings of the Mac app clears the whole history, after a confirmation
     ([issue #84](https://github.com/amatos/Pastetron/issues/84)). It can't be undone, and also forgets the item
     that Command-Z would bring back. New copies are recorded as before.
   - While history syncs, clearing also removes the items from iCloud and all other devices, and the confirmation
     says so. Each item is removed like a single one, so this also works without a connection, and items that
     another device adds in the meantime stay. Sync stays on, unlike after "Delete Data from iCloud". The button
     is off until everything from iCloud has arrived, because clearing would miss the rest.
   - While sync is paused in the free version, clearing only affects that Mac, because the free version can't reach
     iCloud. The items come back once sync continues, and the confirmation says so
     ([issue #144](https://github.com/amatos/Pastetron/issues/144)).
   - The button says what it clears: "Clear History on All Devices" while history syncs, and otherwise "Clear Local
     History". In a free version that never synced, it is just "Clear History".
9. **Launch at login.** An opt-in setting, off by default.
   - When macOS starts the app at login, it starts silently, without opening a window.
   - When the user opens the app, it shows the history, whether or not it was already running.
10. **Size cap.** History has a maximum total size, configurable in the settings window. The oldest
    items are removed first.
    - Total: 250 MB, 500 MB, 1 GB, 2 GB or 5 GB, defaulting to 250 MB
    - Single item: copies over 50 MB are not recorded (fixed, not a setting)
11. **Deduplication of copied entries.** CloudKit does not support unique constraints, so the app
    detects duplicates itself, including duplicates that arrive through sync.
    - Only identical content is a duplicate. The same text with different formatting is a separate
      entry.
    - Copying a duplicate moves the existing entry to the top and restarts its age.
12. **Search.** Users can search their history. An item is found by its text, its link address, the
    name of its source app or its content type, ignoring case and accents.
    - The list has the focus when history opens. Typing a letter, digit or symbol continues in the
      search field above it, and so does Command-F.
    - In the search field, the up and down arrows move the selection and Return copies the selected
      item. Delete edits the search text.
    - Content types are found by their full name only, such as "image".
    - On the Mac, images are also found by the text they show. Vision recognizes it in the background, once
      for each image, including those already in history. The text stays on that Mac
      ([issue #19](https://github.com/amatos/Pastetron/issues/19)).
    - Vision's accurate level can't run in a virtual Mac, which has no Neural Engine. The fast level is used there,
      and misreads some letters.
    - A checkbox on each image and a setting for all images turn this off, which deletes the recognized text.
      An image needs both to be on. The setting doesn't change the checkboxes.
    - Both sync. For each image, the latest choice wins, and off wins a tie. It has its own date, so that it
      doesn't compete with a new copy of the image. The setting applies on the Mac right away, and is sent to
      iCloud once there is a connection. If a Mac that turns sync on disagrees with iCloud, off wins.
13. **Paste into app.** On hold, and not part of any version. Choosing an item would paste it into the
    app the user was in. macOS allows this only with a permission that gives full control of the Mac
    ([issue #21](https://github.com/amatos/Pastetron/issues/21)).
14. **Global shortcut.** A system-wide shortcut opens the history, and closes it if it is in front.
    User-configurable, defaulting to Control-Command-V.
15. **iCloud sync, opt-in.** Everything in history syncs between the user's Macs. Off by default,
    because clipboard history is sensitive.
    - All synced Macs share the same age and size limits. With separate limits, the Mac with the
      shortest one would delete items from the others.
    - When a Mac turns sync on and iCloud already has different limits, the app shows both values of
      each limit. The user chooses between them, with the larger one preselected. A chosen local value
      replaces the one in iCloud. The dialog explains what changes on this Mac and on the user's other
      devices, including any items that would be deleted.
    - After that, the latest change to a limit applies to all synced Macs.
    - A Mac that turns sync on uploads nothing until it knows whether iCloud already has limits and has
      fetched everything once.
    - The interface mode, the screen edge and the ignored apps list stay separate on each Mac
      ([issue #27](https://github.com/amatos/Pastetron/issues/27)).
    - When sync is turned off, the app asks whether to delete the copy in iCloud. A button in the
      settings window does the same at any time
      ([issue #28](https://github.com/amatos/Pastetron/issues/28)).
    - Deleting the copy in iCloud turns sync off on every device. Macs keep their local copies, while iPhones
      and iPads erase theirs. A Mac that was offline at the time must not upload its history again
      ([issue #26](https://github.com/amatos/Pastetron/issues/26)).
    - If the user deletes PasteTron's data in System Settings, or resets the encrypted data in iCloud, each
      Mac turns sync off and deletes its local history too. Apple requires this.
    - If the user signs out of iCloud, switches accounts, or turns iCloud off for PasteTron in System Settings,
      sync turns off and the Mac keeps its history.
    - When PasteTron can't use iCloud, it shows the steps to fix that and a button that opens System Settings.
      The button doesn't open the iCloud page, because Apple documents no link to it
      ([issue #45](https://github.com/amatos/Pastetron/issues/45)).
    - For each item, the latest change wins. A deletion wins unless the item was copied again afterwards.
      When PasteTron removes an item by itself, because of a limit or a duplicate, any newer copy wins.
    - A setting controls whether Universal Clipboard copies, made on another device, are recorded. It
      is on by default, as in earlier versions. Such a copy can come from an app that is ignored on the
      other Mac, so the dialog for turning sync on warns about this and suggests turning the setting
      off. The README explains it too. It needs checking by hand
      ([issue #31](https://github.com/amatos/Pastetron/issues/31)).
    - Turning sync on gives all local items new sync IDs. Otherwise, items that other Macs deleted while
      sync was off would also be deleted from this one.
    - Items removed without a connection are removed from iCloud once it is back. If sync is turned off first,
      that happens when it is turned on again on the same Mac, unless the history in iCloud was replaced or the
      item was copied again. The dialog for turning sync off says so if there are such items
      ([issue #64](https://github.com/amatos/Pastetron/issues/64)).
    - While history syncs, items outside the limits are deleted only after iCloud confirmed the limits.
      Without a connection, they stay until it is back.
    - macOS does not announce every change from other Macs, so the app doesn't depend on that. It asks
      iCloud every five minutes, when history opens, and every 15 seconds while history is open.
    - The name and header color of the source app sync with each item. If the app is not installed on a Mac,
      its header shows that name instead of the icon, on that color, and search finds the item by it.
    - Images sync with their dimensions and a preview: HEIC, up to 480 pixels on the longer side and up to
      100,000 bytes. They are made just before the upload, so that no image is uploaded without them. Items
      synced before v0.7.0 don't have these details and are not uploaded again.
    - Sync between Macs is tested by hand with one physical Mac and one virtual Mac.
16. **Item layout and number shortcuts.** Each history item shows where it came from, and the most
    recent items are quick to reach from the keyboard. Details are in
    [issue #3](https://github.com/amatos/Pastetron/issues/3).
    - Every item has a header with its content type, when it was copied and the source app's icon.
      The header takes its color from that icon, or is neutral gray if the source is unknown.
    - Images sit on a checkerboard and show their dimensions in pixels.
    - The selected item has an accent-colored border instead of a filled highlight.
    - While Command is held, the first 10 items show their numbers: 1 to 9, then 0. Command and a
      number copies that item, as Return does. A number without Command starts a search. During a
      search, the numbers belong to the first 10 results.

17. **iOS app.** Shows the synced history on an iPhone or iPad. The decisions are in
    [issue #46](https://github.com/amatos/Pastetron/issues/46), and the full requirements in
    [issue #29](https://github.com/amatos/Pastetron/issues/29).
    - The device mirrors iCloud. It never merges duplicates or changes the limits, and changes iCloud only when
      the user removes an item, adds an entry, changes whether the text in an image is recognized, or deletes all
      data.
    - Items outside the limits are deleted from the device, but not from iCloud. If the limits are raised, the
      device downloads its copy again.
    - Images and formatting stored in files are downloaded when they are needed.
    - Removed items, added entries and changed text recognition are queued on the device. Deleting all data is
      never queued.
    - "Searchable text" is a checkbox below each image, and a switch when adding one, so that no Mac recognizes the
      text before the user can turn it off. The app doesn't show whether the setting for all images is off.
    - Pasted files are refused, as on the Mac, except for images.
    - Copies stay on the device, unless a setting lets them reach other devices through Universal Clipboard. It is
      off by default and doesn't sync ([issue #48](https://github.com/amatos/Pastetron/issues/48)).
    - The history is hidden whenever the app is not in front. The app lock is optional.
18. **Privacy policy in every language.** Both apps include the policy from `PRIVACY_POLICY/` and link to the
    latest version on GitHub. Every language that the apps are offered in
    ([issue #82](https://github.com/amatos/Pastetron/issues/82)) also needs a translation of the policy,
    reviewed by a native speaker, in `PRIVACY_POLICY/POLICY-<language>.md`. Each translation says that the
    English version applies if the two differ.

## Technical decisions

- macOS 26 or later, Xcode 27, Swift 6, SwiftUI, with AppKit for the side panel.
  - The app itself builds for macOS 15.4, which `NSPasteboard.accessBehavior` needs. One test uses
    `NSHostingSceneRepresentation`, which needs macOS 26.
- The iOS app ([issue #29](https://github.com/amatos/Pastetron/issues/29)) is in the same Xcode project and needs
  iOS 27. `Shared/` holds the code that belongs to both apps.
- Two versions of the Mac app ([issue #57](https://github.com/amatos/Pastetron/issues/57)). The free one is public
  from v0.8.3 on. The paid one is only on TestFlight until v1.0.0.
  - **Paid, on the App Store:** the Mac app with iCloud sync, and the iOS app. One purchase covers both.
  - **Free, on GitHub:** the Mac app without iCloud sync. It updates itself with Sparkle
    ([issue #89](https://github.com/amatos/Pastetron/issues/89)), which the App Store doesn't allow. Its settings
    say that sync requires the App Store release. If sync was on there, it is paused: items that the free version
    removes because of the limits, or that the user clears, stay on the other devices, and the settings warn about
    what happens when sync continues.
    It is a separate Xcode target, `PastetronFree`, because a target can't link a package in only some builds.
    `make archive-paid` checks that the App Store version contains nothing from Sparkle.
  - Sparkle downloads updates in its own service, so the free version has no network access of its own and previews
    can't load remote content. It asks on the second launch whether to check automatically, sends no system
    profile, and never installs without asking. In the menu bar, the window of an update found in the background
    opens behind other windows, so the icon gets a dot until the user has seen it. A notification would need
    permission.
  - The update feed is at `https://pastetron.matos.cc/appcast.xml`, on GitHub Pages
    ([issue #145](https://github.com/amatos/PasteTron/issues/145)). Installed copies keep this address, and with an own
    subdomain the feed can move without an app update. Each release has its feed attached, and a workflow publishes it.
    Sparkle refuses updates that aren't signed with the private key, even if someone else controls the feed.
  - Only the signature decides whether a build has sync, so there is no license check. Anyone with an Apple
    Developer account can build the app with sync in their own iCloud container.
  - Both use the same bundle ID, so that history and settings carry over from the free version. They can't be
    used side by side on one Mac.
- App sandbox stays on in both versions. The App Store requires it.
- The name people see is `PasteTron`. Identifiers, file names and code keep `Pastetron`, so that settings,
  history and iCloud data carry over.
  - **Exception:** the storage list under iCloud > Manage in System Settings shows `Pastetron`, from the iCloud
    container ID ([issue #51](https://github.com/amatos/Pastetron/issues/51)). The container stays as it is:
    containers can't be renamed or deleted, and Apple refused `iCloud.cc.matos.PasteTron` as not available,
    probably because it differs only by case. A new ID would have to differ in more than that.
- Bundle ID `cc.matos.Pastetron`, signed with the project's team.
  - **Breaking change in v0.6.1:** the ID was `cc.matos.macOS.Pastetron` in v0.5.0, so macOS treats
    v0.6.1 as a new app. History, settings and permissions start fresh, and the old app has to be
    deleted by hand. There are no other users yet, so the release notes don't mention it.
- The build number is the date and time of the build in UTC, as `YYYYMMDD.HHmmss`, without zeros at the
  start of the time, because App Store Connect drops them. The Makefile sets it. It must only go up, also
  across versions.
- The iOS app doesn't use `CKSyncEngine`, which can't leave out fields and would download every full image. It
  fetches changes with `CKDatabase.recordZoneChanges`, and stores the change token together with the items.
- The history on iOS uses `FileProtectionType.complete`. Its files are unreadable while the device is locked, so
  there is no sync in the background.
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) for the global shortcut. Its
  license ships with the app in `ThirdPartyLicenses.txt`. The license of Sparkle is in `PastetronFree/`, so that only
  the free version contains it.
- SwiftData stores history on each Mac. `CKSyncEngine` syncs it through the container
  `iCloud.cc.matos.Pastetron` ([issue #37](https://github.com/amatos/Pastetron/issues/37)).
  - The folder with the history file is excluded from backups, so they don't keep items past the age limit
    ([issue #100](https://github.com/amatos/Pastetron/issues/100)).
  - If the Mac app can't open the history file, the user can quit or start with an empty history. The old files
    then move to a "Damaged History" folder next to it, which no limit deletes. A second alert shows where it is
    and how to delete it in Finder or Terminal ([issue #117](https://github.com/amatos/Pastetron/issues/117)).
  - If the Mac app can't read or save history, a notice above the list says so. It tries again every minute, and
    keeps unsaved changes in memory until then
    ([issue #110](https://github.com/amatos/Pastetron/issues/110)).
  - Each item is one record. Everything about it is encrypted, except for its random sync ID. Content over
    100 KB is stored in files, because the rest of a record must fit in 1 MB.
  - Each history has its own zone, named after its ID. Uploads to a deleted history fail, so an outdated Mac
    can't bring it back. The shared limits are in a separate zone that survives the deletion.
  - A deleted item leaves a record without content, with the date of the deletion. The Mac that deleted
    the item removes the record after 30 days, or later if sync is off at that time.
  - What still has to be uploaded is saved together with each change, so nothing is lost if the app quits.
- Development and testing use the development iCloud environment, and automated tests use a separate bundle
  ID. The schema is deployed to production just before the release, and only once it is approved. The
  development schema must have all fields first, which takes a small and a large item of each content type.
  - In development builds, turning PasteTron off in the iCloud section of System Settings has no effect, so check
    that with a production-signed build.

## Constraints

- **Copies carry no reliable source app.** macOS does not report which app wrote to the clipboard.
  The usual approach is to use the frontmost app when the change is noticed, which can be wrong for
  menu bar items or fast app switches. Ignored apps therefore need requirement 3 as a second
  safeguard. The source app shown on each item (requirement 16) has the same limitation.
- **Clipboard access is permission-controlled.** macOS can ask the user before an app reads the
  clipboard, and the user can deny it. Requirement 7 covers this.
