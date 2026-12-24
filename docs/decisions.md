# Decisions, Apple APIs, and open points

Last updated 2026-12-24. The [design](superpowers/specs/2026-12-23-mac-and-iphone-design.md) says what the app does. This page records why, what was rejected, and what nobody has proved yet.

## Decisions

| Decision | Reason |
| --- | --- |
| Files live in a private CloudKit database | iCloud Drive files, even in a hidden app folder, can be opened from Finder. The owner doesn't want that. |
| No encryption of its own for files in iCloud | The goal is a locked browser, not a new file format. Advanced Data Protection adds end-to-end encryption. The Cryptomator, age, and Unified Vault formats were considered and dropped. |
| The system prompt is the only lock | The app had its own PIN. The device passcode could reset it, so it added nothing. |
| The Mac asks for Touch ID only after **Unlock** | No prompt appears on a Mac that nobody is using. The iPhone asks when the app opens. |
| Pieces of 4 MB | A larger piece makes every start and skip slower. |
| One file uploads at a time | Whether parallel uploads help is unknown. Measure one large upload first. |
| A failed upload resumes for 7 days, on the same Mac, when the owner adds the file again | The app compares checksums with the pieces in iCloud, so it never joins two different files. |
| The cache holds 10 GB and survives a lock | A short interruption must not throw away loaded video. Its key exists only in memory. |
| Sound stops when the vault locks | The owner chose this, for recordings too. |
| The iPhone only plays and marks favorites | The owner organizes on the Mac. |
| The Mac toolbar has **Select** but no Move To, Export, or Delete | The owner wants it minimal. Drag selected items to move them. The menus of a single file do the rest. |
| Two levels of folders | The owner prefers it. Imported files from deeper folders move up to the second level. |
| Subtitles for recordings only, in `zh-CN`, `zh-TW`, and `en-US`, never saved | The owner chose this. The app can read a whole recording, but it can't easily get the sound of a streamed video. |
| The loading line is faint and goes away when loading is done | A bright bar drew attention when nothing was left to do. |

## Rejected

| Idea | Reason |
| --- | --- |
| `CKSyncEngine` | It mainly syncs lists, which already works. Streaming pieces would still need this code. |
| File Provider | It shows the files to other apps and leaves readable copies on disk. |
| `BGContinuedProcessingTask` | It isn't available on the Mac, which does all the uploading. |
| Spotlight | It would put file names in the system's search index. |
| Tags from Foundation Models | The owner dropped tags. An M2 gets only the smaller model, and the safety filter can block private pictures. |
| A Cryptomator fork | Its Mac app is Java and its iPhone app is Swift, so every feature would be built twice. |
| Autoplay, loop, subtitle files, a slideshow | The owner dropped them. |
| Special handling for files that are only in iCloud Drive | The owner said not now. Use **Download Now** in Finder before adding them. |

## Apple APIs in use

| Job | API | Where |
| --- | --- | --- |
| Storage and sync | CloudKit: `recordZoneChanges`, `modifyRecords` with `.ifServerRecordUnchanged`, `encryptedValues`, `CKAsset` | `CloudStore.swift`, `Positions.swift` |
| Cache and checksums | CryptoKit: `AES.GCM`, `SHA256` | `CloudStore.swift` |
| Unlocking | LocalAuthentication: `.deviceOwnerAuthentication` | `Auth.swift` |
| Streaming | `AVAssetResourceLoaderDelegate` | `Media.swift` |
| Player | `AVPlayerView` on the Mac, `AVPlayerLayer` with its own controls on the iPhone | `MacPlayer.swift`, `PhonePlayer.swift` |
| Thumbnails | `AVAssetImageGenerator`, ImageIO | `Media.swift` |
| Subtitles | Speech: `SpeechAnalyzer`, `SpeechTranscriber`, `AssetInventory`, `AssetInputSequenceProvider` | `Subtitles.swift` |
| Other files | Quick Look | `MacBrowser.swift`, `PhoneBrowser.swift` |
| Cellular and Low Data Mode | Network: `NWPathMonitor` | `NetworkWatch.swift` |
| Mac layout | `NavigationSplitView`, `CommandMenu`, `focusedSceneValue`, `dropDestination` | `MacBrowser.swift`, `MacCommands.swift` |

The Mac player sets `updatesNowPlayingInfoCenter` to `false`. Otherwise a title could appear in Control Center.

### What iCloud holds

| Zone | Record | Encrypted fields | Ordinary fields |
| --- | --- | --- | --- |
| `Items` | `Item` | `name`, `thumbnail`, `info` | `parent`, `isFolder`, `size`, `pieceSize`, `trashed`, `favorited` |
| `Pieces` | `Piece` | `digest` | `file`, a `CKAsset` |
| `Positions` | `Position` | `seconds`, `duration`, `saved` | none |

## Not proved yet

The tests and both Xcode 27 builds pass on GitHub. Nobody has tried any of these:

- The app on a Mac or an iPhone, or with real iCloud. Start with a long video, and then try 4K at 1.5×.
- Face ID and Touch ID. On iOS 27 the screen may stay covered for about 2 seconds after Face ID.
- Whether Apple supports the three subtitle languages on these devices, and how accurate the text is.
- Drops on the sidebar, the menu commands, and Command-L in full screen.
- The position of the loading line inside the iPhone slider.

Nobody but the author has reviewed the commits after `0ab5cd4` (Favorites). Get an independent review before real files go in.

## Known limits

- Two devices can disagree: if one restores a file while the other deletes it forever, the file is lost.
- If the connection drops during Delete Forever, a file can stay in Recently Deleted without its contents. Delete it again.
- Two items can get the same name after a connection problem. No file is lost.
- Changes from the other device appear after an unlock or a refresh.
- Quitting the app stops an upload. Add the file again to resume it.
- Playback doesn't adapt to a slow connection. It always streams the original file.

## Ideas for later

Offline watching, preview frames while scrubbing, Picture in Picture, AirPlay, a refresh by itself while the app is open, and finding duplicates. Picture in Picture conflicts with locking, and the way the app streams probably rules out AirPlay video.
