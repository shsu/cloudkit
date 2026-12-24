# Try subtitles on your Mac

This command turns the speech in videos and recordings into subtitles, and prints them. It saves nothing, changes no file, and never opens the vault. Apple's speech recognition runs on your Mac, so no sound leaves it.

You need Xcode 27, macOS 27, and a Mac with an M2 or later.

1. Copy a few videos or recordings with speech into one folder.
2. In the `cloudkit` folder, run this:

   ```bash
   swift run -c release --package-path SubtitleTrial subtitle-trial zh-CN ~/Desktop/trial/*
   ```

   `zh-CN` is Mandarin as spoken in mainland China. Use `zh-TW` for Taiwan and `zh-HK` for Cantonese. If your Mac doesn't support one, the command lists those it does. macOS may download the language once.
3. Play one of the videos next to the subtitles. Check the words and the times.

The last line for each file says how fast it went. Subtitles that appear during playback need clearly more than 1.5 times, because that is the fastest speed of the player.
