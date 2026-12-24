# CloudVault: a Mac manager and an iPhone player

Status: approved on 2026-12-23, and built. [Decisions](../../decisions.md) lists later choices and what nobody has tried on a device yet.

## Intent

CloudVault is a private media library for one person. It recreates what was useful about Dropbox Vault: files that open only behind Face ID, Touch ID, or the device passcode, and that don't show up in Finder, Files, Photos, or iCloud Drive.

The owner adds and organizes videos on the Mac. They watch on the iPhone, on the couch or while traveling. Today both versions are nearly the same app. This design gives each device its own job.

Success means two things:

- Loading and tidying the library on the Mac is quick, even with several hundred files.
- Opening the iPhone app leads straight to watching something, with no management controls in the way.

## Goals

1. The Mac app manages the library and plays it.
2. The iPhone app browses and plays, and changes nothing in the library.
3. A short interruption on the iPhone, such as answering a message, doesn't throw away video that has already loaded.
4. Long videos can load well ahead, up to 10 GB, and one button clears the cache.
5. Both apps open the same vault and share one implementation of storage, locking, and playback.

## Non-goals

- Offline watching. It comes later, as its own design. A large cache can hold a whole film, but it doesn't survive the app closing.
- Autoplay, loop, separate subtitle files, and a slideshow. The owner dropped these.
- Sharing with other people, and versions for other platforms.
- Encryption beyond what iCloud provides. The local cache stays encrypted.

## Anti-goals

The result fails, even if it works technically, in any of these cases:

- A file in the vault can be opened from Finder or Files.
- Playback or a file name is available while the vault is locked.
- A sync conflict or an interrupted upload loses a file.

## Constraints

- Swift 6.4, SwiftUI, macOS 27, and iOS 27. No third-party packages.
- Files live in the owner's private CloudKit database, in 4 MB pieces. There is no server.
- The storage layout stays compatible. New fields and record types are allowed. Existing ones keep their meaning.
- An iPad runs the iPhone screens. It gets no layout of its own.

## What existed before this design

The current app is about 1,900 lines of Swift. It has never been built in Xcode or run on a device. Its storage and locking logic passes tests against a stand-in for CloudKit. The stand-in and those tests sit outside the app's folder and aren't in this repo yet. The screens and the player have only had a syntax check.

| Area | State |
| --- | --- |
| Storage | Upload in pieces, streaming, rename, move, Recently Deleted, restore, delete forever, export |
| Locking | The system prompt, with Face ID or Touch ID and the device passcode as the fallback. Locks when the iPhone app goes to the background. On the Mac, locks after 5 idle minutes, on sleep, and on screen lock. Known bug: closing the Mac window leaves the vault unlocked |
| Player | Play, pause, back 30 seconds, forward 30 and 60 seconds, 1×, 1.25×, and 1.5×, loading bar, resume on the same device |
| Browser | Thumbnail grid, video lengths, details, muted 2× preview from the middle |
| Mac only | Select several items, move, export, delete |
| Cache | Up to 1 GB on disk, 896 MB of it ahead of playback. Encrypted with a key held in memory. Deleted on every lock |

## Approaches considered

| Approach | Trade-off |
| --- | --- |
| **One app, two sets of screens (chosen)** | One project, one app ID, and one iCloud setup. A change to a shared part affects both devices, so both need checking. |
| Two apps with a shared core | Each app can be released separately, but there are two sets of app and iCloud settings to maintain. |
| Two separate projects | Every storage or player fix is made twice, and a mismatch could damage files. |

The owner chose the first. The app already has this shape, and separate releases have little value for an app with one user.

## Structure

One Xcode target builds both apps. The code is split into three parts:

- **Shared:** storage, cache, vault state, the system unlock prompt, the player engine, the photo viewer, thumbnails, and the grid cell.
- **Mac:** the manager window, selection, sorting, search, import, drag and drop, and Mac lock triggers.
- **iPhone:** the browsing screen, the touch player, and iPhone lock triggers.

Screens belong to one platform. Shared code keeps a platform check only where Apple's own interfaces differ, such as `UIImage` and `NSImage`.

The iPhone screens never call an operation that adds, renames, moves, deletes, restores, or exports. Marking a favorite is their only change to the library. The shared code still contains those operations.

## Mac: manager and player

Everything the Mac app does today stays. It gains the following.

- **Sort** by name, date added, size, or length, in either direction. Folders stay first. The choice is remembered on that Mac. Items without a length sort last.
- **Search** by name across the whole vault, ignoring case and accents. Results show the folder that each item is in. Items in Recently Deleted don't appear.
- **Add folders** through the Add menu or by dropping them from Finder. The app recreates the folder structure. It skips hidden files, symbolic links, and the contents of packages, and says how many it skipped. If a folder with the same name exists, the new one gets a number, as files do now. One failed file doesn't stop the rest.
- **Keep working during an import.** Importing runs in the background with its own progress and a Cancel button. Browsing, moving, renaming, and playing stay available. Files added during an import join the queue. Cancel keeps the files that finished.
- **Importing continues after the vault locks.** The import keeps the names it needs in memory, and nothing on the lock screen shows them. After unlocking, the app shows the full list of failures.
- **Drag items onto a folder** in the grid to move them. Dragging a selected item moves the whole selection. An item can't be dropped into itself or its own subfolder. Dragging out to Finder isn't supported, because it would leave an unlocked copy.
- **Watch without being locked out.** The 5-minute idle lock doesn't run while a video or recording is playing. When playback pauses or ends, a fresh 5 minutes starts. Sleep, screen lock, and Command-L still lock at once. Hover previews don't count as playing.
- **Sidebar:** Vault, Favorites, Recently Deleted, and the folders. Dropping an item on Vault takes it out of its folder.
- **Subtitles for recordings,** on both devices, in Chinese (Mainland or Taiwan) or English (US). The device makes them while a recording is open, and nothing saves them.
- **Two levels of folders.** New folders, moves, and imports keep to it. Files from deeper folders of an import go into the second level.
- **Menu bar:** every action of the toolbar and the player. The commands are disabled while they make no sense.
- **Player:** the player of AVKit without its Now Playing link, so that no title reaches Control Center.
- **Favorites:** a heart in the player, in the photo viewer, and in the menu of each file. The sidebar has a place for them, and they follow the Sort menu there. They sync between devices, and the iPhone has the same.
- **Closing the window locks the vault.** The other lock triggers keep working without an open window.

```
┌ Vault ▸ Travel ───────────── [Search] [Sort ▾] [Add ▾] [Select] [Lock] ┐
│  [folder]     [folder]     [▶ 12:04]    [▶ 1:02:40]   [▶ 3:15]        │
│  Japan        Drone        harbor.mp4   concert.mov   train.mp4       │
└───────────────────────────────────────────────────────────────────────┘
```

## iPhone: player

The iPhone app loses Add, New Folder, Rename, Export, Delete, and Recently Deleted. It keeps the grid, folders, Details, refresh, Lock, the photo viewer, and hold to preview. Files that aren't media still open in Quick Look, on both devices. Its Share button may let the owner save a copy, which is acceptable because the vault is unlocked at that point. An empty vault says "Add files on your Mac".

- **Favorites:** a row at the top of the first screen, latest first.
- **Continue watching:** a row below the favorites on the first screen with up to 10 partly watched videos and recordings, most recent first. The row is hidden when there are none.
- **Sort and search** work as on the Mac. Sort is in the More menu, and Lock always stays in the toolbar.
- **Hold the video** to play at 2×. Letting go returns to the chosen speed.
- **Double-tap** the left side to go back 30 seconds, or the right side to go forward 30 seconds.
- **Full screen:** the controls hide after 3 seconds of playback and return on a tap. The video fills the screen when the phone is turned sideways.
- The existing buttons stay, including forward 60 seconds and the three speeds.

```
┌ Vault ─────────── [⋯] [Lock] ──┐      ┌ ✕                     harbor.mp4 ┐
│ [Search]                       │      │                                  │
│ Continue watching              │      │   ⟲30        (video)       30⟳   │
│ [▶ 41 min left] [▶ 3 min left] │      │                                  │
│ Folders and files              │      │ ━━━━●────────────────────────────  │
│ [folder] [folder] [▶ 12:04]    │      │  ⟲30   ⏸   30⟳   60⟳   1.25×     │
└────────────────────────────────┘      └──────────────────────────────────┘
```

## Resume across devices

A video stopped on the Mac continues from the same place on the iPhone, and the other way around.

- Each position is saved to CloudKit in its own record, separate from the file's record. Saving a position can therefore never conflict with a rename or a move.
- The app saves when playback stops, when the vault locks, and once a minute during playback. It also keeps a local copy, which it uses when iCloud can't be reached.
- If two devices disagree, the most recent save wins.
- Positions refresh when the vault unlocks and when the list refreshes.
- The current rule stays: a video starts from the beginning if it stopped in the first 10 seconds or the last 5%, or if it is shorter than a minute. Such a video leaves Continue watching.
- Deleting a file forever also deletes its position.

## Cache and locking

Before this design, locking deleted the cache, and the cache held 1 GB. Now locking keeps the encrypted pieces on disk and their key in memory, and the cache holds up to 10 GB. Both changes apply to both devices.

### What a lock does

- Locking still stops playback at once, clears names, thumbnails, and decrypted data from memory, and stops loading.
- Unlocking and reopening the same video uses the pieces that are already there.
- The cache becomes unreadable when the app's process ends, because the key exists only in memory. The leftover files take up space until the next launch, which deletes them. iOS can end an app in the background at any time, so a loaded film isn't guaranteed to survive a long break.
- Readable copies made for Quick Look are still deleted on every lock.

The cost is that the cache key stays in memory while the vault is locked. That is acceptable here, because the lock has never protected against someone who can read the app's memory.

### How the 10 GB is used

- Up to 9 GB lies ahead of playback, and the rest is for skipping back. At 10 Mbps, 9 GB is about 2 hours of video.
- The cache holds pieces from several videos. When it is full, the piece unused for longest goes first.
- The cache always leaves at least 5 GB free on the device. If space runs short, it loads less and playback continues.
- On cellular data, a personal hotspot, or Low Data Mode, the app loads at most 896 MB ahead, as it does today.
- Loading happens only while the app is open and unlocked. The iPhone screen stays on while an open video is still loading, even when it is paused. Otherwise the phone would lock and stop the loading.

### Clear Cache

The More menu on both devices shows **Clear Cache** with the space in use, such as "Clear Cache (3.2 GB)". It deletes the cached pieces at once. It doesn't touch files in the vault or the places where videos stopped. The item is disabled when the cache is empty.

## Failure behavior

- **No connection:** the list from the last refresh stays usable while the vault is unlocked. After a lock, the app needs a connection to show the list again.
- **Interrupted folder import:** files that finished stay. The summary lists the ones that failed. Unfinished pieces are cleaned up at the next refresh, as now.
- **A file deleted forever elsewhere while it plays:** playback stops with a message when it reaches a part that isn't cached. A file moved to Recently Deleted keeps playing until it is closed.
- **A position that can't be saved:** no message. The local copy is sent at the next save.

## Checking the result

1. Before any new feature, the current app must build in Xcode 27 and play a long video from real iCloud on both devices. Streaming is the least proven part, and everything here depends on it.
2. The app and the CloudKit stand-in with its tests move into this repo, so that storage, cache, resume, sort, search, and import logic can be tested without a device.
3. Each screen gets a short manual checklist in the README, because gestures, playback, and Face ID need a real device.
4. Use test files until every check passes. Real files go in only after the move to the production database.

## Later

- **Offline watching:** a "Keep on this iPhone" choice. It needs its own decision on where the key lives, and the file list has to be available without a connection.
- **Preview frames while scrubbing.** These have to be made when a file is added, so files added before that feature would need another pass on the Mac.
- **Picture in Picture.** It conflicts with locking when the app goes to the background.
- **AirPlay video.** The way the app feeds the player probably rules it out. Screen mirroring should work.
- **Finding duplicates** on the Mac.

## Left to the builder

- File names, type names, and how the project file assigns code to each platform.
- The look of the sort control, the search results, and the player's hidden-controls animation, within the standard system style.
- The record and field names for positions.
