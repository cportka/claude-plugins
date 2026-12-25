# video-bug-analyzer

Give Claude a screen recording and it can find the bug in it.

Claude can't watch video, so this plugin uses `ffmpeg` to pull out the frames that matter: a contact
sheet of the whole clip, then close-ups from just before and after the moment you point to. Claude
reads those and explains what went wrong.

It also works on recordings that have no bug. Claude can list the features shown in a demo, copy out
the text on screen, or describe the colours and movement in a clip you like.

## Install

In Claude Code:

```
/plugin install video-bug-analyzer --marketplace cportka/claude-plugins
```

On a version before 2.1.275, run `/plugin marketplace add cportka/claude-plugins` first, then
`/plugin install video-bug-analyzer@portka-tools`.

## Try it

- "The menu flickers at about 0:12 in bug.mov. What's happening?"
- "Does this animation loop cleanly, or is there a jump?"
- "List every screen and feature shown in demo.mp4."

A rough time for the bug helps more than anything else.

## What it can check

Stutter and dropped frames, freezes and hangs, flicker, black or blown-out frames, loop seams, uneven
frame timing, movement, colour palettes, text on screen, sizes and distances, and two clips side by
side. `extract-frames.sh --help` lists every mode.

## What you need

`ffmpeg` and `ffprobe`, which come in one package: `brew install ffmpeg` or
`sudo apt-get install -y ffmpeg`. Some modes also use `python3`, and reading text in a region uses
`tesseract`. Without ffmpeg, a screenshot of the bad moment still works.

## What it runs, writes and sends

- **The plugin uploads nothing.** `ffmpeg` runs on your machine, and frames go into a `.frames` folder
  where you're working. Frames that Claude opens become part of your conversation, like any picture
  you show it.
- **It installs nothing unless you say so.** If ffmpeg is missing, it tells you and stops. You can let
  it use your package manager, which may need `sudo` (`VBA_ALLOW_INSTALL=1`), or download a ready-made
  build whose checksum it verifies (`VBA_ALLOW_DOWNLOAD=1`, kept in `~/.cache/portka-video-bug-analyzer`).
- **When a session starts,** a short script looks for ffmpeg and tells Claude if it's missing. That
  script installs, downloads and writes nothing.
- **`--check-update`** reads this plugin's public version number from GitHub, only when you run it.
- **Feedback** is a pre-filled GitHub issue that you open and post yourself.

## More

[Source and changelog](https://github.com/cportka/claude-plugins) ·
[Privacy](https://github.com/cportka/claude-plugins/blob/main/PRIVACY.md) ·
[Security](https://github.com/cportka/claude-plugins/blob/main/SECURITY.md) ·
[MIT license](https://github.com/cportka/claude-plugins/blob/main/LICENSE), © Chris Portka
