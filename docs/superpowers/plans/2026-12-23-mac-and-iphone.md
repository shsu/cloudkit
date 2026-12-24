# Plan: a Mac manager and an iPhone player

Status: built. Only the checks on real devices are open. This plan builds the [approved design](../specs/2026-12-23-mac-and-iphone-design.md).

## How the work runs

- The tasks run in order. Each one ends in a state that works, with its own commit.
- Tasks marked **Gate** need the owner's Mac or iPhone. Work stops there until the check passes.
- New logic gets a failing test first, and then the code.
- A task is done when the logic tests pass and both apps compile. GitHub Actions checks both on every push.
- Use test files until Gate 3 passes.

| Task | Result | Needs the owner |
| --- | --- | --- |
| 1. Bring the app into the repo | The app and all tests are here | No |
| 2. Compile on GitHub | Build errors are found and fixed | No |
| **Gate 1** | A long video streams from real iCloud on both devices | Yes |
| 3. Keep the cache through a lock | Answering a message loses nothing | No |
| 4. 10 GB cache and Clear Cache | A long video loads well ahead | No |
| 5. Mac locking | Closing the window locks, and playing holds off the idle lock | No |
| 6. Separate the screens | The iPhone app has no management controls | No |
| **Gate 2** | The cache and locking work on real devices | Yes |
| 7. Sort and search | On both devices | No |
| 8. Resume across devices | Stop on one device, continue on the other | No |
| 9. Import queue and folders | The Mac stays usable during a long import | No |
| 10. Drag into folders | Moving items by hand on the Mac | No |
| 11. iPhone player | Gestures, hidden controls, and Continue watching | No |
| **Gate 3** | The full checklist passes, and the app moves to the production database | Yes |

## Task 1: Bring the app into the repo

**Files:** `App/`, `Core/`, `CloudVault.xcodeproj`, `Config.xcconfig`, `README.md`, `.gitignore`, `StorageTests/`, `scripts/make_project.rb`

1. Copy the current app to the top level of the repo.
2. Add the storage tests as `StorageTests/`. Its `Sources/App` holds symbolic links to the real files, so it always tests the shipped code.
3. Add the script that generates the Xcode project. Replace its absolute paths with paths relative to the repo.
4. Give `Config.xcconfig` an optional include of `Local.xcconfig`, and ignore that file in Git. The owner's team ID and app ID then stay out of the public repo.
5. Where a storage test waits for a fixed time, wait for a condition instead if the test allows it. Slow GitHub machines would otherwise cause false failures.
6. Format the code once with `.swift-format`, in its own commit. Fix the three forced unwraps that the linter reports, in `Media.swift` and `Tree.swift`.

**Done when:** the 26 core tests and the 30 storage tests pass from a fresh clone.

## Task 2: Compile on GitHub

**Files:** `.github/workflows/check.yml`

1. Add a Linux job in the `swift:6.4.1` container that runs `swift format lint --strict` and both test packages.
2. Add a job on the `xcode-27` runner that builds the Mac app and the iPhone Simulator app without signing, with warnings treated as errors. Both apps target version 27, so a deprecated API fails the build.
3. Fix every build error and every concurrency warning. The screens and the player have only had a syntax check, so expect some.
4. Plant one lint error, one failing test, and one build error on throwaway commits. Check that each one turns its job red, and then remove them.

The workflow gets read-only permissions and no secrets.

**Done when:** both jobs are green, and the planted failures were caught.

GitHub doesn't charge for standard runners in public repos. A private repo has a monthly allowance, and Mac time uses it faster. If the repo becomes private, run the Mac job only on request.

## Gate 1: Streaming works on real devices

The owner does these steps:

1. Create `Local.xcconfig` with the team ID and app ID.
2. Run the app on the Mac, and add a video that is at least 30 minutes long.
3. Run the app on the iPhone. Play that video, skip to the middle, and switch to 1.5×.
4. Hold a video thumbnail on the iPhone, and check the preview.
5. Work through the README checks that cover adding, renaming, and locking.

**If streaming fails:** stop and redesign playback before any other task. The fallback is to download a video to the encrypted cache and serve it to the player from there.

## Task 3: Keep the cache through a lock

**Files:** `App/CloudStore.swift`, `StorageTests/Tests/AppTests/`

1. Split `forget()`. A lock still clears the tree, records, change token, and decrypted pieces, and cancels loading. It now keeps finished pieces, their folder, and the key.
2. Remove unfinished pieces from the cache on a lock.
3. Give each download its own file name. Today two downloads of the same piece share one path. After a lock, the older one could delete the newer one's file.

**Tests, written first:**

- After a lock and unlock, reading loaded pieces asks iCloud for nothing.
- After a lock, no decrypted data or name stays in the store, and loading has stopped.
- Lock during a download, unlock, and read the same piece again. The piece is correct and stays cached.
- A new app launch deletes what the last one left behind.

The existing test `cacheOnDiskIsUnreadableAndGoneAfterLock` asserts the old behavior. It changes to check that the files stay unreadable. The design approved this change.

## Task 4: 10 GB cache and Clear Cache

**Files:** `App/CloudStore.swift`, `App/VaultModel.swift`, `App/Views.swift`, `App/CloudVaultApp.swift`

1. Set the cache to 2,560 pieces, with up to 2,304 of them (9 GB) ahead of playback.
2. Check free space before loading ahead. Below 5 GB free, evict the oldest piece that isn't about to play. If there is none, stop loading ahead. The piece that playback needs now always loads.
3. Watch the network with `NWPathMonitor`. On an expensive or constrained connection, load at most 224 pieces (896 MB) ahead.
4. Add `clearCache()` and the space in use. Show **Clear Cache (3.2 GB)** in the More menu, disabled when the cache is empty.
5. Keep the iPhone screen on while an open video is loading.

Free space and the network state are passed in, so the tests can set them.

**Tests, written first:**

- Low space evicts first and then stops loading ahead, and the needed piece still arrives.
- A metered connection stops at 224 pieces. Returning to Wi-Fi continues.
- Clear Cache removes every file, reports zero, and leaves the vault's files and positions alone.
- Choosing which piece to evict stays fast with 2,560 pieces. Measure it before and after.

## Task 5: Mac locking

**Files:** `App/CloudVaultApp.swift`, new `Core/Sources/Core/IdleLock.swift`

1. Move the idle, sleep, screen lock, and quit triggers from the window to an app delegate, so they work without a window.
2. Lock when the last vault window closes. Remove the New Window command. The app keeps running, so an import can finish and the cache survives.
3. Hold off the idle lock while a video or recording plays. Start a fresh 5 minutes when it pauses or ends. Hover previews don't count.

**Tests, written first:** a table of idle time, playing state, and time since playback stopped, with the expected decision.

## Task 6: Separate the screens

**Files:** `App/Shared/`, `App/Mac/`, `App/iPhone/`, `scripts/make_project.rb`

1. Move shared code to `App/Shared`. Split `Views.swift` and the player screen into Mac and iPhone files. Each platform file is compiled only for its platform.
2. Remove Add, New Folder, Rename, Export, Delete, and Recently Deleted from the iPhone screens. Show "Add files on your Mac" in an empty vault.
3. Keep everything the Mac has today.
4. Fail the GitHub check if a file in `App/iPhone` calls an operation that changes the library.

**Done when:** both apps build, and the new check fails on a planted call.

## Gate 2: Cache and locking on real devices

1. Load a video on the iPhone, answer a message, and return. After Face ID, the video must still be loaded.
2. Load a long video over Wi-Fi with the video paused. The screen must stay on.
3. Use Clear Cache, and check that the space comes back.
4. Close the Mac window and reopen it. The vault must ask for Touch ID or the Mac password.
5. Play a video on the Mac for more than 5 minutes without touching anything. It must keep playing.

## Task 7: Sort and search

**Files:** `Core/Sources/Core/Tree.swift`, both browsing screens

1. Add sorting by name, date added, size, and length, in both directions. Folders come first. Items without a length come last in both directions. Equal items fall back to name, so the order never jumps.
2. Add search across the vault that ignores case and accents and returns each item with its folder path. Leave out everything in Recently Deleted, including the contents of a deleted folder.
3. Remember the sort choice on each device.

**Tests, written first:** a table for each sort and direction, ties, missing lengths, accents, and an item inside a deleted folder.

## Task 8: Resume across devices

**Files:** `App/Shared/CloudStore.swift`, `App/Shared/VaultModel.swift`, new `Core/Sources/Core/Position.swift`

1. Store positions in their own zone, `Positions`, with one record per file. Each holds the seconds, the duration, and the time of the save.
2. Create the zone when it is missing, because existing vaults don't have it.
3. Save on stop, on lock, and once a minute during playback. Keep a local copy, and send it with the next save if iCloud can't be reached.
4. When a save conflicts, keep the newer one.
5. Save a finished video as finished. Deleting the record would let an old copy from the other device bring the position back.
6. Delete the position when its file is deleted forever.

**Tests, written first:** two devices, a conflict in each direction, an offline stop that is sent later, a finished video that stays finished, and a rename that never conflicts with a position.

## Task 9: Import queue and folders

**Files:** new `App/Shared/ImportQueue.swift`, new `Core/Sources/Core/FolderScan.swift`, `App/Shared/VaultModel.swift`, Mac screens

1. Move importing out of the shared progress line into its own queue with progress and Cancel. Files added later join the queue.
2. Scan folders. Skip hidden files, symbolic links, and packages, and count them.
3. Recreate the folders first, and then add the files. Number a new folder if its name is taken.
4. Keep the names the queue needs while the vault is locked, so new files still avoid taken names. Show nothing from the queue on the lock screen. Show the full list of failures after unlocking.
5. Cancel stops at the next batch, keeps finished files, and removes the pieces of the unfinished one.
6. Keep the Mac awake while the queue runs.

**Tests, written first:** nested folders, each kind of skipped item, a failure in the middle, Cancel, renaming and moving during an import, and a lock during an import with a taken name.

## Task 10: Drag into folders

**Files:** Mac screens

1. Drag items onto a folder to move them through the existing `move`. A selected item brings the whole selection.
2. Use a private data type that other apps can't read, so nothing can be dragged out.
3. Refuse a drop that `moveTargets` doesn't allow.

`move` and `moveTargets` already have tests. Check the gesture by hand at Gate 3.

## Task 11: iPhone player

**Files:** `App/iPhone/`, new `Core/Sources/Core/ContinueWatching.swift`

1. Replace Apple's built-in controls on the iPhone with a plain video layer and our own controls, because the built-in ones compete for the same gestures. Add a scrubber with the elapsed and total time.
2. Hold the video for 2× and release to return to the chosen speed. It works only while playing.
3. Double-tap the left or right side to skip 30 seconds.
4. Hide the controls after 3 seconds of playback. Keep them visible when paused or when VoiceOver is on.
5. Add Continue watching with up to 10 items, most recent first, with the time left. Leave out finished and deleted items.

**Tests, written first:** the Continue watching order, limit, and exclusions. The gestures are checked at Gate 3.

## Gate 3: Before real files go in

1. Work through the full README checklist on both devices. Tasks 3 to 11 each add their own checks to it.
2. Deploy the CloudKit schema to production, and switch both apps to the production database.
3. Add one real folder, export it, and compare it with the original.

## What could go wrong

| Risk | Where it shows | Response |
| --- | --- | --- |
| Streaming from iCloud stalls or fails | Gate 1 | Stop and redesign playback |
| iOS ends the app in the background and the cache is lost | Gate 2 | Expected. Offline watching is the real fix |
| The CloudKit stand-in behaves differently from iCloud | Any gate | Correct the stand-in, and add the case as a test |
| Live video doesn't play inside the iPhone's hold menu | Gate 1 | Show the preview above the grid instead |
| The Xcode 27 runner is missing or slow | Task 2 | The owner builds in Xcode and pastes errors |

## Not in this plan

Offline watching, preview frames while scrubbing, Picture in Picture, AirPlay, and finding duplicates. Autoplay, loop, separate subtitle files, and a slideshow stay dropped.
