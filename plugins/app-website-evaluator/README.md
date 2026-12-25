# app-website-evaluator

Ask Claude how good a website or app is, and get a scorecard with the most useful fixes first.

Each area gets a score out of 100 and the evidence behind it: the tag that's missing, the header
that's wrong, the line where the text is too faint to read. It covers search and crawling, readiness
for AI assistants, link previews, security, speed, accessibility and growth. Anything it couldn't
check is marked as not checked, so a high score never hides a gap.

## Install

In Claude Code:

```
/plugin install app-website-evaluator --marketplace cportka/claude-plugins
```

On a version before 2.1.275, run `/plugin marketplace add cportka/claude-plugins` first, then
`/plugin install app-website-evaluator@portka-tools`.

## Try it

- "Evaluate https://example.com and tell me what to fix first."
- "Score the build in ./dist before I launch."
- "Is the text on my site easy to read, in dark mode too?"

## Accessibility, measured

It applies the page's own styles to its HTML and works out the contrast of the real text, in light,
dark and phone layouts. It also checks form labels, image descriptions, headings, dead links and
whether people can zoom. Findings come with line numbers. Where text sits on a photo, it says it can't
tell.

## Three ways to give it a site

- **A live address:** `evaluate-site.sh --url https://example.com`
- **A built folder,** with no network: `evaluate-site.sh --dir ./dist`
- **HTML you already have,** for when a page can't be fetched directly: `evaluate-site.sh --html page.html`

Add `--json` for output that another tool can read.

## What you need

`bash` and `python3`, plus `curl` for a live address.

## What it runs, writes and sends

- **With a live address,** it requests that site's page, headers, `robots.txt`, `sitemap.xml`,
  `llms.txt` and `security.txt`, and the stylesheets the page links to, which can be on another host.
  The requests name themselves `portka-app-evaluator` and carry nothing about you.
- **With a folder or saved HTML,** it stays offline unless you also give it an address.
- **It changes nothing on the site** and sends the results nowhere. It writes no files besides
  temporary ones.
- **Nothing runs when a session starts.**

## More

[Source and changelog](https://github.com/cportka/claude-plugins) ·
[Privacy](https://github.com/cportka/claude-plugins/blob/main/PRIVACY.md) ·
[Security](https://github.com/cportka/claude-plugins/blob/main/SECURITY.md) ·
[MIT license](https://github.com/cportka/claude-plugins/blob/main/LICENSE), © Chris Portka
