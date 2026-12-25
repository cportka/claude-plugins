# Integrating `claude-plugins` (portka-tools) into a repo

Drop this file into any repo to onboard it — and its Claude Code session — to the
`portka-tools` marketplace at [`cportka/claude-plugins`](https://github.com/cportka/claude-plugins).
You never copy plugin code in; you add a marketplace **reference** and enable the plugins.

## 1. Enable the marketplace

**Option A — let `repo-bootstrap` write it** (if you have the plugin or the repo checked out):

```
plugins/repo-bootstrap/skills/repo-bootstrap/scripts/bootstrap-repo.sh --plugin video-bug-analyzer --ci
```

It also prints a **one-paste CLI fallback** (`/plugin marketplace add …` + `/plugin install …`)
in case Claude Code's permission classifier blocks the committed-settings path (it can flag
enabling a third-party plugin until you approve it). In a web session where the classifier refuses
the write outright, run with **`--print-only`** and create `.claude/settings.json` by hand from the
printed output — a human-authored write isn't classifier-gated.

Add **`--portka-standard`** to also install the Portka standard setup — a workflow `CLAUDE.md`
(branch per change, tests + CI, merge on green), permissions allow/deny rules matched to the loop, and an enforced
SemVer `VERSION`/`CHANGELOG`/`README` sync with a basic `tests/run-tests.sh` — across `--scope`
`user`|`project`|`both` (default `both`). Commit the project files: `CLAUDE.md` and the deny rules reach
web sessions too, the allow rules don't.

**Option B — by hand.** Create `.claude/settings.json` in the repo root:

```json
{
  "extraKnownMarketplaces": {
    "portka-tools": { "source": { "source": "github", "repo": "cportka/claude-plugins" } }
  },
  "enabledPlugins": { "video-bug-analyzer@portka-tools": true }
}
```

Add more plugins as extra `enabledPlugins` rows (e.g. `"repo-bootstrap@portka-tools": true`).

## 2. Commit it, then START A NEW SESSION

This is the step people miss: **`.claude/settings.json` is read only at session start.**
Enabling a plugin mid-session does **not** surface its skill.

1. **Commit** `.claude/settings.json`.
2. **On a computer:** start a new session in the repo and trust the folder, then install the plugin
   once: `claude plugin install video-bug-analyzer@portka-tools --scope project`. Update it later with
   `claude plugin update video-bug-analyzer@portka-tools`.
3. **In web sessions (claude.ai/code):** the committed file isn't enough. They never show the trust
   prompt that adding a marketplace takes, so they
   [skip the one a repo names](https://code.claude.com/docs/en/cloud-environments#what-carries-over-from-your-setup).
   Add it to your account once instead: on claude.ai, **Plugins → Add → Add marketplace →
   `cportka/claude-plugins`**, then add the plugins you want and start a new session.
4. The plugin's SessionStart hook checks for `ffmpeg` and says if it's missing. It installs nothing.

## 3. ffmpeg install & permissions — read this

The method needs `ffmpeg`, and the plugin won't install it unless you say so:

- **Nothing installs itself (1.15.0).** The plugin never runs a package manager, never uses
  `sudo`, and never downloads a binary on its own. Install ffmpeg yourself (`sudo apt-get install
  -y ffmpeg` / `brew install ffmpeg` — both ship **ffprobe**, which several modes need), or opt in
  per run with `VBA_ALLOW_INSTALL=1` (package manager) and/or `VBA_ALLOW_DOWNLOAD=1` (a
  **checksum-verified** static build into the plugin's own cache; pin it with `VBA_FFMPEG_SHA256`).
- **Network allowlist.** `apt`/`johnvansickle` are often blocked; **GitHub release assets
  usually aren't**, which is why the opt-in download prefers a GitHub build (override with the
  `VBA_FFMPEG_URL` env var — it is checksum-verified like any other source).
- **The permission classifier.** Claude Code will **not silently download-and-run an external
  binary** — which matches the plugin's own rule. You can pre-allow the *script* to cut prompts:

  ```json
  { "permissions": { "allow": [
      "Bash(plugins/video-bug-analyzer/skills/video-bug-analysis/scripts/extract-frames.sh:*)"
  ] } }
  ```

  (The internal binary download may still ask once — that's expected.)

**Simplest path of all:** if ffmpeg won't install, **give Claude a still screenshot of the
exact bad moment.** No ffmpeg, no permissions, works every time. This is a first-class option,
not a last resort.

## 4. Use it instead of ad-hoc ffmpeg

Give Claude the screen recording and roughly **when** the bug happens; tell it *"use the
video-bug-analysis skill"* so it stops hand-rolling ffmpeg. The skill does overview →
zoom → timeline → confirm-in-code → report. Direct use:

```
S=plugins/video-bug-analyzer/skills/video-bug-analysis/scripts/extract-frames.sh
"$S" --video bug.mov --fps 2 --contact              # overview contact sheet
"$S" --video bug.mov --timestamps 0:12,0:34 --fps 8 # zoom + before/after strip per moment
```

## 5. Verify

- `.claude/settings.json` is valid JSON with the marketplace + `enabledPlugins` entry.
- `/plugin` lists `video-bug-analyzer@portka-tools` as enabled (CLI).
- Asking Claude to analyze a recording triggers the `video-bug-analysis` skill.
- `extract-frames.sh --help` prints usage; a real run prints an `ffmpeg: ...` version line.

## 6. ffmpeg troubleshooting

| Symptom | Fix |
| :-- | :-- |
| `ffmpeg not found` | The script reports and stops — it installs nothing on its own. Install ffmpeg yourself, or re-run with `VBA_ALLOW_INSTALL=1` (package manager) or `VBA_ALLOW_DOWNLOAD=1` (verified static build). If the network is locked down, give Claude a **still screenshot** of the bad moment — no ffmpeg needed. |
| `ffprobe` missing though ffmpeg works | An ffmpeg-only PATH (npm `ffmpeg-static`). `--probe`/`--list-scenes`/`--pacing`/`--stutter` need ffprobe — install a distro package, which ships both. |
| Deprecation warnings / scene mode misbehaves | Fixed in ≥ 0.2.2 (`-fps_mode` on modern ffmpeg). `claude plugin update video-bug-analyzer@portka-tools` or re-fetch in a fresh session. |
| Scene mode writes 0 frames | Lower the threshold (`--scene 0.05`) or go dense (`--fps 4`). |
| Too many frames / token blowup | Use `--fps 2 --contact` for the overview, then `--timestamps` to zoom. |

## 7. Report a problem → drives a new version

Run the bundled assembler — it auto-collects the plugin/ffmpeg/OS details and prints a
copy-paste report **plus a prefilled one-click GitHub issue link**:

```
plugins/video-bug-analyzer/skills/video-bug-analysis/scripts/report-feedback.sh \
  --ran "<commands>" --outcome "<what happened>" --notes "<suggestions>"
```

Open that link in **any browser** to file it — it needs no GitHub token, no repo scope, and
no network from the session itself.

**Why not fully automatic?** A session can't silently submit feedback: outbound network is
governed by the environment allowlist, the GitHub MCP is scoped to *your* repo (not
`cportka/claude-plugins`), and the permission model blocks silent posting. So if your
session's GitHub MCP can reach `cportka/claude-plugins`, Claude can file it directly;
otherwise use the one-click link, or paste the report to the maintainer. Either way the
report is complete and the intake drives a fix + new version.
