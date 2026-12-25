# tab-chord-formatter

Paste a messy guitar tab or chord sheet and get it back clean: chords over the right words, tidy
section labels, a header with the key, capo and tuning, and tab lines that line up.

It can also make a PDF songbook from one song or many, in the same type throughout, with as many songs
to a page as you like.

## Install

In Claude Code:

```
/plugin install tab-chord-formatter --marketplace cportka/claude-plugins
```

On a version before 2.1.275, run `/plugin marketplace add cportka/claude-plugins` first, then
`/plugin install tab-chord-formatter@portka-tools`.

## Try it

- "Clean up this chord sheet." Then paste it, or give Claude the file.
- "The chords are over the wrong words here. Can you line them up?"
- "Make a PDF songbook from these six songs, one to a page."

## How it works

A script does the mechanical part. It strips leftover web formatting, makes the section labels match
and tidies blank lines. It never changes the spacing inside a line, because that spacing is what puts
a chord over a word.

Claude does the part that needs judgement, such as putting chords back over the right syllables when
pasting has scrambled them, and working out where the verses and choruses start.

## What you need

`python3`. PDFs also need Chrome or Chromium. Without one, it writes a page you can print from any
browser.

## What it runs, writes and sends

- **Everything happens on your machine.** The script has no network access of its own and uploads
  nothing. Text that Claude reads or cleans up is part of your conversation, like anything you paste.
- **It writes only the file you ask for,** plus temporary files while it makes a PDF.
- **Nothing runs when a session starts,** and nothing is installed.

## More

[Source and changelog](https://github.com/cportka/claude-plugins) ·
[Privacy](https://github.com/cportka/claude-plugins/blob/main/PRIVACY.md) ·
[Security](https://github.com/cportka/claude-plugins/blob/main/SECURITY.md) ·
[MIT license](https://github.com/cportka/claude-plugins/blob/main/LICENSE), © Chris Portka
