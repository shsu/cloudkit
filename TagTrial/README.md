# Try tags and subtitles on your Mac

This command tags the photos, videos, and recordings in a folder, and writes subtitles for speech. It never opens the vault, and it changes none of your files. Apple's models run on your Mac, so no file leaves it.

You need Xcode 27, macOS 27, and a Mac with an M3 or later and at least 12 GB of memory. Smaller Macs have a smaller model, and the command stops there.

1. Copy about 20 files into one folder. Include photos, videos with and without speech, and recordings. The command doesn't look into subfolders.
2. In the `cloudkit` folder, run this with the path of your folder:

   ```bash
   swift run -c release --package-path TagTrial tag-trial ~/Desktop/trial en-US
   ```

   `en-US` is the language that people speak in the recordings. Without it, the command uses the language of your Mac. macOS may download that language once.
3. Open `report.md` in the new **Tag Trial** folder, and compare the tags with the files.
4. Play a video with its `.srt` file in a player that supports subtitles, such as VLC, and check the text and its timing.

The report and the subtitles are ordinary files that say what is in yours. Delete them when you are done.

For each file, note whether the tags are right, wrong, or missing. The report also shows how long each file took, and which ones Apple's safety filter blocked.

To try other tags, edit the list in `Sources/tag-trial/Tagger.swift`.
