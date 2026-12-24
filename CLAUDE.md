# CloudVault

A private media vault for one person. The Mac app manages and plays files. The iPhone app browses, plays, and marks favorites.
Read the [design](docs/superpowers/specs/2026-12-23-mac-and-iphone-design.md) before changing behavior, and the [plan](docs/superpowers/plans/2026-12-23-mac-and-iphone.md) for the order of work.
Read [decisions](docs/decisions.md) before you suggest a feature, change an Apple API, or reopen a choice. Record each new decision there.

## Check every change

Run these before you call a change done:

```bash
swift format -i -r App Core
```

```bash
swift format lint --strict -r App Core
```

```bash
swift test --package-path Core --parallel
```

On Linux, also run the storage tests. They replace CloudKit with a stand-in:

```bash
swift test --package-path StorageTests
```

- GitHub Actions runs the lint and the tests, and compiles both apps with Xcode 27. A change isn't done until it is green.
- Warnings are errors. Fix the cause. Don't silence a rule or weaken a test.
- A compile or a passing test doesn't prove playback, gestures, Face ID, or real iCloud. Say which of these nobody has tried on a device.

## Platform

- Support macOS 27 and iOS 27 only. Don't add `#available`, fallbacks, or code for older systems.
- Use the current API, never a deprecated one. If you aren't sure that an API exists or is current, check Apple's documentation instead of guessing.
- Use Apple frameworks only. Ask before you add a package.
- Use SwiftUI. Use UIKit or AppKit only where SwiftUI has no equivalent.

## Swift

- The project uses Swift 6 language mode, and code runs on the main actor by default. Mark slow file or image work `@concurrent`.
- Use `async`/`await`, `@Observable`, and Swift Testing. Don't use completion handlers, `ObservableObject`, or XCTest in new code.
- Don't use `!`, `try!`, or `as!`. Handle the missing case.
- Avoid `@unchecked Sendable` and `nonisolated(unsafe)`. If Apple's API forces one, give the reason in a comment on that line.
- Throw `VaultError` from storage code. Never drop an error that could mean lost data.
- Put logic that needs no Apple framework in `Core`, with a test. Write the test first and watch it fail.

## Rules that protect the owner's files

- **After every `await`, assume the vault has locked.** Compare the saved `session` or `generation` before you change state.
- A lock stops playback at once. It clears names, thumbnails, and decrypted data from memory, and deletes readable copies.
- Never write a readable copy outside `OpenFiles`. The cache on disk is always encrypted.
- Never show or log a file name while the vault is locked. Don't use `print`.
- Upload the pieces first and the listing last. Delete the pieces first and the listing last.
- Save with `.ifServerRecordUnchanged`, so that one device never overwrites another's change.
- Keep existing CloudKit record types and fields as they are. Only add new ones.
- The iPhone screens never add, rename, move, delete, restore, or export. Marking a favorite is their only change to the library.

## Interface

- Give every icon-only button a text label for VoiceOver.
- Clear sheets and previews when the iPhone app becomes inactive, so that the app switcher shows nothing.

## Repository

- This repo is public. Never commit a team ID, a personal app ID, a real file name, or a key. Personal settings go in `Local.xcconfig`, which Git ignores.
- After you add or move a Swift file, run `scripts/make_project.rb`. Don't edit the Xcode project by hand.
- Don't add autoplay, loop, separate subtitle files, or a slideshow. The owner dropped them.
