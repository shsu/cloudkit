# Set up CloudVault

CloudVault is a private photo, video, and audio library that opens with Face ID or Touch ID. Your device passcode or Mac password also opens it. You add and organize files on the Mac. On the iPhone, you play them and mark favorites. It keeps your files in your private iCloud database, so they don't appear in Finder, Files, or iCloud Drive.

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
4. Under **Signing & Capabilities**, check that the iCloud container is selected and shows no error. Don't choose a team or change the container there, because Xcode would write your IDs into files that Git uploads.
5. Choose **My Mac** or your iPhone, and then run the app.
6. Unlock the vault. The iPhone asks by itself when you open the app. On the Mac, choose **Unlock** or press Return.

## Check it with test files

Do the checks in this order. If streaming fails, stop there, because the player depends on it.

### Streaming and storage

1. Add a video of at least 30 minutes on the Mac, and keep the original. Check that it starts before the whole file has downloaded, and that you can skip to the end.
2. Refresh the iPhone app, and play the same video there. Skip to the middle, and then change the speed to 1.5×.
3. Export the video on the Mac, and then compare the copy with the original.
4. Rename a file, and then open it. The content must be unchanged.
5. Search for the file name in Finder, in the Files app, and on iCloud.com. You must find only the original.

### Locking

1. Open a file on the Mac, and then press Command-L. The preview must close. Look in `~/Library/Containers/<your bundle ID>/Data/tmp/Vault`. It may hold one folder of encrypted `.piece` files, but no file that you can open. While files are being added, readable copies of them stay there until they have arrived.
2. Close the Mac window. The app must stay in the Dock. Click its icon. The vault must be locked. Choose **Unlock**. The Mac must ask for Touch ID or your password.
3. Play a video that has a title in its metadata. The Movie Inspector of QuickTime Player shows one. Open Control Center. It must not show the title. Repeat this in full screen, and then press Command-L. The video must be gone.
4. Open and close **Details**, a document preview, and the file picker. The vault must stay unlocked.
5. Bring another app to the front, and then lock the screen of the Mac. The vault must be locked when you return. Repeat this with sleep.
6. Play a video on the Mac for more than 5 minutes without touching anything, once in the window and once in full screen. It must keep playing. Pause it. The vault must lock about 5 minutes later.
7. Play audio on the iPhone, and then lock the screen. The sound must stop, and the app must ask for Face ID when you return. Cancel the question. It must not come back until you tap **Unlock**.
8. Open a file on the iPhone, and then open the app switcher. The picture of the app must show neither the file nor any name. Repeat this during a search.

### Cache

1. Open a short video and pause it. A faint line must grow, inside the position slider on the iPhone and below the picture on the Mac. When everything is loaded, the line must go away. Then turn on airplane mode, and then play the rest.
2. Load part of a video, lock the vault, and unlock it. Open the video again. The loaded part must still be there.
3. Pause a long video on the iPhone while it loads. The screen must stay on until loading stops.
4. Play a long video over cellular data. Loading must stop about 896 MB ahead.
5. Choose **Clear Cache** in the More menu. The size must drop to zero.

### Resume

1. Stop a video in the middle on the Mac. Refresh the iPhone app and open the video. It must continue from the same place. Repeat this the other way around.
2. Play a video on the iPhone, and then go to the Home Screen. Wait 10 seconds, and refresh the Mac app. The Mac must continue from there.
3. Stop a loaded video in airplane mode, and then quit the app. Turn airplane mode off and unlock the app. The other device must get the position after a refresh.
4. Watch a video to the end. It must leave **Continue watching** on the iPhone and start from the beginning on both devices.

### Adding and organizing on the Mac

1. Drop a folder that has subfolders onto the window. Then add one with **Files and Folders** in the Add menu. The same folders must appear in the vault, up to two levels. Drop a file from Finder onto a folder in the vault. It must land in that folder. Drop another one onto the thumbnail of a file. It must land in the open folder.
2. Add a few photos and videos from your Photos library. All of them must arrive.
3. While files are being added, open a folder, play a video, and rename a file. All of that must work.
4. Lock the vault while files are being added, and unlock it later. The files must be there, and the lock screen must not have shown any name.
5. Turn Wi-Fi off for a minute while a large file is being added. The app must wait, and then carry on from the same place.
6. Quit the app halfway through a large file. Open it, unlock it, and add the same file again. The percentage must start near where it stopped. Play the video to the end.
7. Choose **Cancel Import** while a large file is being added. Complete files must stay, and the interrupted one must not appear.
8. Choose **Select** and click two files. The other toolbar buttons must stay in place. Drag one of the two onto a folder. Check on the iPhone that both moved. Try to drag a file to the desktop. Nothing must arrive there.
9. Open a folder, and then drag a file onto **Vault** in the sidebar. The file must leave the folder. Drag it onto a folder in the sidebar. It must be in that folder.
10. Add a folder with three levels of subfolders. All files must arrive, and the vault must show only two levels. Drag a folder that holds a folder onto another folder. The app must refuse and say why.
11. Sort by each choice in both directions, and then reopen the app. The choice must remain.
12. Search for a file inside a folder. The result must show the name of the folder.
13. Click, Command-click, and right-click a file. They must open it, select it, and show its menu.
14. Delete a file, restore it, delete it again, and then choose **Delete Forever** in **Recently Deleted**. It must disappear on the iPhone after a refresh.
15. Choose **Details** from the menu of a video. Compare the codec, resolution, and bitrate with QuickTime Player.
16. Rest the pointer on a video thumbnail. It must play from the middle, at double speed and without sound.
17. Choose **Export Everything**, and then open some of the exported files.

18. Try each command in the File, Edit, View, Go, and Playback menus. While the vault is locked, the commands that change, sort, or play files must be gray.

### Favorites

1. Choose the heart while a video plays on the iPhone. Close the video. It must be in the **Favorites** row, and its thumbnail must show a heart.
2. Refresh the Mac app. Choose **Favorites** in the sidebar. The same video must be there. Right-click it and choose **Remove from Favorites**. Refresh the iPhone app. It must be gone from the row.

### Subtitles

Do this on the Mac and on the iPhone.

1. Open a recording of Chinese speech and choose its language. Subtitles must appear and match the speech. Skip forward and back. They must follow.
2. Choose another language, and then **Off**. The old subtitles must go.
3. Lock the vault while subtitles are being made. No text may stay visible. On the Mac, the folder `Vault` from the first check under Locking must hold no readable copy.

### Player on the iPhone

1. Check that you can't add, rename, move, delete, or export anything.
2. Play a video. The controls must hide after 3 seconds. One tap must show them, and another must hide them.
3. Double-tap the right side, and then the left side. The video must skip 30 seconds forward, and then back.
4. Choose 1.25×, and then hold the video. It must play at double speed, and return to 1.25× when you let go.
5. Drag the position slider far ahead. Playback must continue from there.
6. Turn the phone sideways. The video must use the whole screen.
7. Hold a video thumbnail. It must play from the middle, at double speed and without sound.
8. Swipe through a folder of photos, and then zoom in on one.
9. Turn on VoiceOver. The controls must stay visible, and a swipe up or down on the position slider must change the time.

## Move to the production database before you add real files

Apps that you run from Xcode use CloudKit's development database, which can be erased from the CloudKit Console.

1. Finish all the checks above first. They create every record type and field, and production accepts only what was deployed. A missing field makes deleting or resuming fail.
2. Deploy the schema of your container to production in the CloudKit Console.
3. Add the key `com.apple.developer.icloud-container-environment` with the value `Production` to both `.entitlements` files.
4. Run the app again. It starts empty because the two databases are separate.

## Favorites

To mark a favorite, choose the heart in the player or in the photo viewer. You can also use the menu of a file: right-click it on the Mac, or hold it on the iPhone. The **Favorites** row at the top of the first iPhone screen shows the latest one first. On the Mac, choose **Favorites** in the sidebar, which follows the Sort menu.

## Player shortcuts on the Mac

| Key | Action |
| --- | --- |
| Space | Play or pause |
| Left arrow | Back 30 seconds, or the previous photo |
| Right arrow | Forward 30 seconds, or the next photo |
| Shift and right arrow | Forward 60 seconds |
| Escape | Close |
| Command-click a file or folder | Select it |

The app remembers where you stopped, on all your devices. It starts from the beginning if you stopped in the first 10 seconds or the last 5%, or if the recording is shorter than a minute.

If the connection drops during an upload, the app waits and carries on from the same place. It gives up after about 15 minutes without a connection. If you quit the app during an upload, add the unfinished files again.

When you add a file again within 7 days, on the same Mac, the app carries on from the part that arrived. It first checks that this part is still in iCloud and matches the file. If the file changed, the upload starts from the beginning. The unfinished part counts toward your iCloud storage. The app deletes it at a refresh after the 7 days, or at the next refresh if you choose **Cancel Import**.

The vault has two levels of folders, such as Trips and then Japan. When you add a folder that goes deeper, the files from the deeper folders go into the second level. The app tells you how many folders it left out.

When you add a folder, the app skips hidden files, links, and packages, and tells you how many it skipped.

While a video or recording is open, the app loads ahead even when playback is paused. A faint line shows how much is ready, inside the position slider on the iPhone and below the picture on the Mac. It goes away when the rest can play without a connection.

The cache holds up to 10 GB, and up to 9 GB of it lies ahead. On cellular data, on a hotspot, or in Low Data Mode, the app loads at most 896 MB ahead. It always leaves at least 5 GB of the device free.

The cache is encrypted, and it stays when the vault locks. Quitting the app makes it unreadable, and the next launch deletes it. iOS can also quit the app in the background, so don't count on the cache for a flight. To change the size, edit the default values of `kept` and `ahead` in `App/Shared/CloudStore.swift`. Each unit is one 4 MB piece.

The app plays the formats that Apple's player supports, such as MP4, MOV, MP3, and M4A. It can't play MKV or WebM video. Export those files on the Mac to open them in another app.

## Subtitles for recordings

Open a recording, and then choose a language from the captions button next to the heart: Chinese (Mainland), Chinese (Taiwan), or English (US). The device turns the speech into text while you listen. Nothing is saved, and no sound leaves the device. Closing the recording discards the subtitles.

The device may download the language from Apple once. It loads the whole recording first, so the first subtitles take a moment. Videos have no subtitles.

## Keep your files safe

- Run **Export Everything** on the Mac regularly. Arq and Time Machine can't back up the iCloud database, but they can back up an export.
- Store exports on an encrypted disk. Exported files aren't locked.
- Don't delete the app's data in iCloud settings. That erases the files on every device.
- Turn on Advanced Data Protection if you don't want Apple to hold the keys.

The lock belongs to the device. It doesn't encrypt anything. Anyone who knows your iPhone passcode or Mac password can open the vault.

## Why it works this way

[Decisions, Apple APIs, and open points](docs/decisions.md) explains the choices, what was rejected, and the known limits.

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

Put new files directly in `App/Shared`, `App/Mac`, or `App/iPhone`. Then run this. Don't edit the project by hand.

```bash
gem install xcodeproj -v 1.28.1
scripts/make_project.rb
```
