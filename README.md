# Set up CloudVault

CloudVault is a photo, video, and audio browser for Mac and iPhone that opens with Face ID, Touch ID, or a 6-digit PIN. It keeps your files in your private iCloud database, so they don't appear in Finder, Files, or iCloud Drive.

You need Xcode 27, macOS 27, iOS 27, and a paid Apple Developer Program membership.

> **Warning:** This version has never run on a Mac or an iPhone. Use copies of unimportant files until every check below passes.

## Build the app

1. Next to `Config.xcconfig`, create a file named `Local.xcconfig`. Git ignores it, so your values stay out of the repo.
2. Put these two lines in it. Use your own team ID, and an app ID that only you use:

   ```
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   VAULT_BUNDLE_ID = com.yourname.cloudvault
   ```

3. Open `CloudVault.xcodeproj`.
4. Under **Signing & Capabilities**, check that the iCloud container is selected and shows no error. Don't choose a team there, because Xcode would write your team ID into a file that Git uploads.
5. Choose **My Mac** or your iPhone, and then run the app.
6. Choose a PIN. The app asks for your device passcode first.

## Check it with test files

1. Add a file on the Mac. Open the iPhone app and check that the file appears.
2. Rename the file, and then open it. The content must be unchanged.
3. Search for the file name in Finder, in the Files app, and on iCloud.com. You must find only the original.
4. Open a file on the Mac, and then press Command-L. Check that the preview closes and that `~/Library/Containers/<your bundle ID>/Data/tmp/Vault` is empty.
5. Open a file on the iPhone, and then open the app switcher. The picture of the app must not show the file.
6. Add a long video. Check that it starts before the whole file has downloaded, and that you can skip to the end.
7. Pause a short video until the bar says **Loaded to the end**. Turn on airplane mode, and then play the rest.
8. Export the same video, and then compare the two files.
9. Play a video at 1.5× speed, and then pause and resume. The speed must stay at 1.5×.
10. Close a video in the middle, and then open it again. It must continue from the same place. Lock the app in the middle of a video, and check the same thing.
11. Hold a video thumbnail on the iPhone, or rest the pointer on one on the Mac. It must play from the middle, at double speed and without sound.
12. Check that video thumbnails show the length. Choose **Details** from the menu of a video, and compare the codec, resolution, and bitrate with QuickTime Player.
13. On the Mac, Command-click two files and choose **Move To**. Check on the iPhone that both files moved.
14. Play audio on the iPhone, and then lock the screen. The sound must stop, and the app must ask for your PIN or Face ID when you return.
15. Swipe through a folder of photos, and then zoom in on one.
16. Choose **Export Everything**, and then open some of the exported files.

## Move to the production database before you add real files

Apps that you run from Xcode use CloudKit's development database, which can be erased from the CloudKit Console.

1. In the CloudKit Console, deploy the schema of your container to production.
2. Add the key `com.apple.developer.icloud-container-environment` with the value `Production` to both `.entitlements` files.
3. Run the app again. It starts empty because the two databases are separate.

## Player shortcuts on the Mac

| Key | Action |
| --- | --- |
| Space | Play or pause |
| Left arrow | Back 30 seconds, or the previous photo |
| Right arrow | Forward 30 seconds, or the next photo |
| Shift and right arrow | Forward 60 seconds |
| Escape | Close |
| Command-click a file or folder | Select it |

The app remembers where you stopped, separately on each device. It starts from the beginning if you stopped in the first 10 seconds or the last 5%, or if the recording is shorter than a minute.

If the connection drops during an upload, the app waits and carries on from the same place. It gives up after about 15 minutes without a connection. Quitting the app during an upload means that you have to add that file again.

While a video or recording is open, the app loads ahead even when playback is paused. The bar above the controls shows how much is ready. When it says **Loaded to the end**, the rest plays without a connection.

The cache holds up to 1 GB, and up to 896 MB of it lies ahead. Longer videos keep loading as you watch. The cache is encrypted, and locking the app deletes it. To change the size, edit the default values of `kept` and `ahead` in `App/CloudStore.swift`. Each unit is one 4 MB piece.

The app plays the formats that Apple's player supports, such as MP4, MOV, MP3, and M4A. It can't play MKV or WebM video. Export those files to open them in another app.

## Keep your files safe

- Run **Export Everything** regularly. Arq and Time Machine can't back up the iCloud database, but they can back up an export.
- Store exports on an encrypted disk. Exported files aren't locked.
- Don't delete the app's data in iCloud settings. That erases the files on every device.
- Turn on Advanced Data Protection if you don't want Apple to hold the keys.

The PIN locks the app. It doesn't encrypt anything. Anyone who knows your device passcode can set a new PIN.

## Test the code

Test the shared code:

```bash
swift test --package-path Core --parallel
```

On Linux, also test the storage code. A stand-in replaces iCloud:

```bash
swift test --package-path StorageTests
```

## Update the Xcode project

Run this after you add or move a Swift file. Don't edit the project by hand.

```bash
gem install xcodeproj -v 1.28.1
scripts/make_project.rb
```
