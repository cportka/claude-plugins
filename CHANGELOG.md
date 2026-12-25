# Changelog

All notable changes to this repository are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). Every pull request bumps the
version and adds an entry below.

## [1.17.1] - 2026-12-25

Getting the plugins listed, and two wrong promises corrected. The form these plugins were submitted through
in July has been replaced by a developer portal that checks each plugin's folder on its own, and it would
have blocked all four for having no README there. **All four plugins → 1.17.1.** PATCH: apart from what
`bootstrap-repo.sh` prints when it finishes, no plugin does anything differently.

> Includes 1.17.0, the accessibility score in `app-website-evaluator`, which wasn't released on its own.

### Added (all four plugins → 1.17.1)
- **A README in each plugin's folder:** what it does, how to install and try it, what it needs, and
  everything it runs, writes and sends. Anthropic's directory shows it as the listing's description, and
  everyone who installs the plugin now gets it too.
- **An icon each** (`.claude-plugin/icon.png`, drawn from `assets/icons/*.svg`). The portal only reads it the
  first time a plugin is saved or submitted.
- **`scripts/directory-check.py`**, which the suite runs: the portal's own rules for each plugin folder, and
  what it will pass to a reviewer. `claude plugin validate` doesn't cover those.

### Fixed
- **Web sessions (repo-bootstrap → 1.17.1).** The plugin, the README, the site and INTEGRATE.md all said a
  committed `.claude/settings.json` loads plugins in claude.ai/code sessions. Those sessions skip a
  marketplace that a repo names, because adding one takes a trust prompt they never show, and they ignore a
  repo's allow rules for the same reason. Every place now gives the step that works, adding the marketplace to
  your claude.ai account, and `bootstrap-repo.sh` says so when it finishes.
- **Submitting.** RELEASING.md §5, DISTRIBUTION.md, `publish.sh` and `verify-live.sh` described the retired
  form and a catalog Anthropic has since deprecated. RELEASING.md now covers the portal, and how to move
  the July submissions to it.
- **PRIVACY.md** said `video-bug-analyzer` may install ffmpeg by itself. Since 1.15.0 it does that only when
  you opt in. The page also says now that frames Claude opens become part of the conversation.
- **Updating.** The README leads with the one step that updates every plugin, **Update marketplace**. It no
  longer says that auto-update can't install new versions, since the docs now say it does.
- INTEGRATE.md no longer says the session-start hook installs ffmpeg.

### Verification
- `claude plugin validate --strict` passes on all four folders, with nothing left to report.
- The new check catches each of 18 ways to break a folder, one at a time, and passes an untouched copy.
- What each README says a plugin writes and sends was checked against its scripts, and for `repo-bootstrap`
  against real runs in empty folders.
- Not checked: the portal's own Validate button, which needs the owner's account.

## [1.17.0] - 2026-12-24

**`app-website-evaluator` scores accessibility** — the biggest gap in #122, where a page graded 98/100
with nine colour pairs under WCAG AA, 25 links to nowhere and an unlabelled field.
**app-website-evaluator → 1.17.0**; the other plugins are unchanged. MINOR.

> **Scores from before 1.17.0 aren't comparable.** Accessibility now carries 15% of the overall. The other
> seven weights were scaled by 0.85, so how they compare with one another is unchanged.

### Added (app-website-evaluator → 1.17.0, #122)
- **An Accessibility dimension**, in every mode. A new bundled script, `a11y-check.py` (Python standard
  library, no browser), builds a tree from the HTML and applies the page's own CSS to it — specificity,
  `@layer`, nesting, custom properties, media queries, `calc()`, `oklch()`, `color-mix()` — then
  measures the **contrast of real text** against what is painted behind it, on desktop and phone layouts
  and in dark mode when the CSS has one. Each failing colour pair is its own FAIL with the ratio, both
  colours, a count and line numbers.
- It also checks labels, button/link/iframe names, `alt`, links to a missing `#id`, `href="#"` stubs,
  blocked zoom, `lang`, heading order, `<main>`, focus outlines, motion, links marked by colour alone,
  `aria-label`s that leave out the visible words, captions, table headers, and more.
- **It says "can't tell" instead of guessing** — text over a photo or a mixed gradient, a fixed header, a
  stylesheet that isn't available. A page built by script is left unscored and the grade starred.
- **`--css <file>`** (repeatable) for `--html` mode. `--url` fetches the page's stylesheets itself;
  `--dir` reads them from disk.
- **"The average hides an F."** When a dimension fails, the scorecard says so under the overall grade
  (`overall.failing` in `--json`).

### Fixed (app-website-evaluator → 1.17.0, #122)
- **Performance advice no longer fights your CSP.** Inlining critical CSS, or an inline `onload` font swap,
  was recommended even when the page's own policy blocks inline code and had just been credited for it.
  The advice now fits the policy: one same-origin stylesheet is a note rather than a warning, and hashes
  are suggested instead of `'unsafe-inline'`.

### Changed
- `html lang` is scored under Accessibility rather than Brand assets.
- The marketplace page passes its own new check: readable code comments, a `<main>`, underlined links.

### Verification
- **Styles, against Chromium 159:** 41,256 computed values across 21 live sites, no differences. On four
  test pages (Bootstrap 5, Tailwind 4, Pico, and one of awkward CSS), 11,444 values with 6 differences,
  all deliberate: Bootstrap tints striped rows with a shadow, which the script counts as background.
- **Backgrounds, against the painted pixels:** solid colours matched in 1,609 of 1,609 cases, gradients in
  114 of 115 (a neighbour's drop shadow darkened the other). It declined to say for 224 more.
- **Verdicts, against axe-core 4.14:** it found 152 of axe's 153 failing colour pairs (desktop, phone and
  dark layouts counted separately); the other sits at 4.49:1. It also reports pairs axe leaves "incomplete", such as text the same colour as its background.
- 58 tests. 44 deliberate breakages of the new code are all caught (7 slipped past the first version of
  the tests, which gained cases for them).
- Not checked: real assistive technology, and sites outside this sample.

## [1.16.1] - 2026-10-15

Triage of #128, a field report from a 27-PR static-site build under the Portka standard, plus its two
follow-up comments. Most of it is the bootstrap scaffold failing *open* or out-permissioned in ways the
standard's own merge-on-green rule turns into real merges. **repo-bootstrap → 1.16.1**,
**app-website-evaluator → 1.16.1**, **video-bug-analyzer → 1.16.1** (hook-path quoting only;
tab-chord-formatter unchanged). PATCH.

### Fixed (repo-bootstrap → 1.16.1, #128)
- **The scaffolded CI failed open.** `validate.yml` / `portka-standard.yml` echoed "nothing to
  validate" and went **green** when `tests/run-tests.sh` was missing, so a PR that renamed or deleted
  the runner merged under merge-on-green. The step is now a plain `run: bash tests/run-tests.sh`, which
  fails closed. `--ci` without a runner says so up front.
- **Least privilege in the scaffold.** Added a top-level `permissions: contents: read` and
  `persist-credentials: false` on checkout (zizmor `excessive-permissions` / `artipacked`). Bumped
  `actions/checkout` and `actions/setup-node` from v4, which are Node 20 actions, to **v7** (Node 24), and
  added `workflow_dispatch` so a run lost to a GitHub incident can be re-run.
- **The settings allowlist disagreed with the contract.** The standard pre-authorizes opening and
  merging PRs, but only git/`gh` was allowlisted, so every MCP PR/CI step of an already-authorized
  loop prompted. `--portka-standard` now also allows the test runner, the GitHub MCP PR/CI/issue tools
  and `WebSearch`/`WebFetch`. Read-only shell isn't listed, because Claude Code already runs that set
  without a prompt. Interpreters and `gh api` stay out.
- **No deny list.** `Bash(git push:*)` / `gh pr:*` / `gh workflow:*` covered force-pushes, pushes to
  `main`, `gh pr merge --admin` and `gh workflow disable`, all of which only prose forbade. Bootstrap
  now writes **`permissions.deny`** for those plus tag pushes and `gh release create`. It merges
  append-only like `allow`, so an owner's own rules survive a refresh. Rules use `:*` (word boundary),
  so the `--force-with-lease` push that the branch-pinned restart needs is still allowed. Bootstrap
  also prints a one-time hint to add a `main` ruleset, the real boundary.
- **The stop-hook fix was reported but unreachable.** The SessionStart notice told the agent to run a
  bare `bootstrap-repo.sh --heal-stop-hook`, which isn't on PATH, so the owner saw the "1 unpushed
  commit" false positive on about 15 turns. The notice now prints the absolute, copy-pasteable command and
  tells the agent to **ask the user once, early**. The stale-standard notice prints the full path too.
- **Old repos never received scaffold fixes.** A workflow bootstrap wrote is never rewritten. The
  SessionStart hook gains a 4th, read-only job: it names the specific gaps in an older
  `validate.yml`/`portka-standard.yml` (fail-open fallback, no `permissions:`, Node-20 checkout) so
  they get fixed by hand in the next PR.

### Changed (repo-bootstrap → 1.16.1, the managed standard block — stamp 1.16.1)
- Step 3: CI must **fail closed**; keep checks strict (a strict parser, dates compared against *now*,
  and test what actually ships when it differs from the source).
- Step 4: holding a push so an in-flight CI run isn't cancelled is fine. Say so once.
- **Pages note:** `upload-pages-artifact` drops dot-paths, so `.well-known/security.txt` silently never
  ships. The note now says to stage an allowlisted `_site/`, set `include-hidden-files: true` (v5), use
  configure-pages v6 / deploy-pages v5, scope `pages`/`id-token: write` to the deploy job, and test the
  staged tree. It also says to ask the owner to allow third-party hosts in the network policy.
- Branch-pinned note: when the remote branch survives merges, `--force-with-lease` is the **normal**
  push. The heal is an ask-once-early item.
- New situational note: `.claude/settings.json` applies only when the repo is the session's
  **primary** working directory, because a second attached repo isn't a configuration root. Make
  settings edits in their own commit. `SKILL.md` says this up front too.

### Fixed (repo-bootstrap + video-bug-analyzer → 1.16.1)
- **SessionStart hook commands quoted `${CLAUDE_PLUGIN_ROOT}`.** Unquoted, a plugin root containing a
  space split into several words and the hook failed to run. Current `claude plugin validate --strict`
  rejects the unquoted form, which is how this surfaced in the pre-merge validate pass. The suite now
  enforces the quoting. This is video-bug-analyzer's only change in this release.

### Fixed (app-website-evaluator → 1.16.1, #128)
- **`--dir` credited a `security.txt` that was never deployed.** Being present in the tree doesn't
  mean it's on the site. When the repo's Pages workflow uses `upload-pages-artifact` without
  `include-hidden-files: true`, the evaluator now **warns** that `/.well-known/` isn't published.
  Otherwise its credit says "present in this tree" and points at `--url` to confirm.

### Repo
- **version-bump-guard missed real releases.** It treated a plugin version as released only if a
  `v<plugin-version>` tag existed, but tags are *repo* releases. repo-bootstrap 1.15.1 shipped inside
  **v1.16.0**, with no v1.15.1 tag, so the guard would have let it change underneath users. "Released"
  now means any `v*` tag's tree carries that plugin at that version.
- **`scripts/verify-live.sh`** — the post-merge "did the sync actually land" check, now step 6 of
  RELEASING §1. It checks the raw files GitHub serves, does a clean `claude plugin install` of every
  plugin in a throwaway HOME (expected version, byte-identical files, scripts parse and `--help`
  runs), and reports whether the Anthropic community catalog lists us yet. That last check is
  informational, because the catalog syncs nightly.
- This repo's own workflows: checkout v7, `persist-credentials: false`, and `contents: read` on
  `validate.yml`.
- Fine-tune pass: the buildwithclaude submission manifest sat at 1.0.0. It's synced, and the suite now
  enforces it. Its README and `prepare.sh` no longer claim the skill installs ffmpeg on first use; it
  hasn't since 1.15.0. HANDOFF's state stamp, its stale untagged-versions note and the wrong
  "open PR on anthropics' repo" line are refreshed. A shipped item came out of IMPROVEMENTS, and the
  deferred #128 items went in: `--pages` spec, `--refresh-ci`, browser-test scaffold, network-host
  hint, tracker-blocked forms.

## [1.16.0] - 2026-08-07

Triage of #124, a field report from a WebGPU visualizer session. One real miss, one whole input
class losing output, and three sharpenings. **video-bug-analyzer → 1.16.0** (other plugins
unchanged). MINOR.

### Fixed (video-bug-analyzer → 1.16.0, #124)
- **`--whiteout` reported "No whiteout" on two sustained full-frame washouts.** The cutoff was
  absolute-only at 220/255, which effectively means "almost pure white": a 1.5 s flash whose *mean*
  frame luma hit 218 on a scene whose median is 44 was reported as clean. Two changes: the absolute
  default drops to **200**, and a span is now also a washout when it sits at **≥ `--white-rel`
  (default 4) × the clip's own median luma**, floored at 140/255. The relative rule is what
  generalizes — on a dark-scene app (space, astronomy, a dark-mode UI) a genuine blowout never
  approaches any absolute cutoff. Reports now name the multiple of the median for each span, and a
  **NEAR-MISS line** states the brightest frame against the effective cutoff plus the exact re-run
  knob, instead of leaving a correct-but-useless verdict.
- **A live-recorded container reported `duration: 0.00s` and lost its cadence header.** A browser
  `MediaRecorder`/`canvas.captureStream` WebM carries no duration and often no `avg_frame_rate` —
  it's written as the stream arrives. `--probe` printed `0.00s`, and because the cadence classifier
  bailed on a zero rate, an affected clip silently got *less* diagnostic output than a sibling that
  happened to carry metadata. Duration now falls back to the **last packet's presentation
  timestamp**, and the cadence line derives the rate from **packets ÷ duration**, labelling it as
  measured rather than declared. Every duration-derived read benefits (`--palette --over-time`
  windows, `--loop-check`'s tail seek).

### Added (video-bug-analyzer → 1.16.0, #124)
- **`--measure` gains `area_px,mean_luma,peak_luma`** — the "does it *expand* or merely *fade*?"
  question, which the bounding box alone cannot answer because a slowly-dimming ball reads as
  "something happening". `area_px` is the matched-pixel count (not the bbox area, which one stray
  pixel inflates): a growing shell climbs, a fading one holds area while luma drops. Implemented as
  columns on the existing mode rather than a separate `--growth`, per the reporter's own reading
  that it is "possibly just `--measure` with an area/luma column"; luma stats subsample on a large
  ROI so a native-resolution crop doesn't dominate the run.
- **`--white-rel <n>`** exposes the relative whiteout cutoff.

### Changed (video-bug-analyzer → 1.16.0, #124)
- **A consented install that fails now says why.** Every stream went to `/dev/null`, so
  `VBA_ALLOW_INSTALL=1` against a stale package index produced a bare "could not be installed" with
  nothing to act on. The output is captured and its tail printed, with a pointer that a persistent
  failure after `update` usually means a restricted mirror or missing sudo rights. The help text's
  manual command now leads with `apt-get update &&` for the same reason.
- **`--stutter` no longer ranks the recorder settling.** With no `--start`/`--end` and no detected
  dead lead-in, the first ~1 s is excluded from the **ranking** (still scanned — a real early freeze
  appears in the freeze gaps), because the opening second of a screen recording almost always wins
  "choppiest window" on merit it didn't earn.

## [1.15.1] - 2026-08-07

Triage of #126, a greenfield-JS field report. Folded into this still-unreleased version rather than
cut as a new one. **repo-bootstrap → 1.15.1.**

### Fixed (repo-bootstrap → 1.15.1, #126)
- **The step 4 carve-out keys on REVERSIBILITY, not firstness** (#126 item 8 — owner-confirmed, and
  the most consequential item here). "A first prod release" reads as *every* greenfield PR #1, so an
  agent correctly following the standard held a green PR the owner expected merged — silently
  inverting the contract's headline promise on the single most common merge in a fresh repo. The
  test is now: don't auto-merge only when merging causes something **a revert cannot undo** (auth or
  provider cutover, data migration, registry publish, coupled multi-service deploy, anything that
  emails/charges/notifies real users), with the explicit counter-example that **a static site
  deploying for the first time is not that — merge it**. The old phrase is gone from the block
  entirely, so it can't be pattern-matched again.
- **The post-merge "1 unpushed commit" false positive is documented, with the right remedy**
  (#126 item 9). Following the branch-pinned restart leaves the local branch exactly one merge
  commit ahead of `origin/<pinned>`, so a hook measuring `origin/<branch>..HEAD` flags work that is
  already on `origin/main` — deterministically, every turn. The block now says to confirm with
  `git rev-list HEAD --not --remotes --count` and **not to push to clear it** (that would put the
  merge commit on the branch whose deletion *is* step 5's confirmation signal), and points at
  `--heal-stop-hook`, which installs the corrected hook that already handles this.
- **The `scripts.test` heads-up no longer cries wolf** (#126 item 1). It fired whenever a `test`
  script existed — including `node --test`, the very script this tool writes — and asserted the
  scaffolded test "will NOT run", which is false: bare `node --test` discovers `tests/*.test.mjs`.
  It now inspects the command, reassures for `node --test`/vitest/jest, and warns only when the
  script plausibly misses it — naming the `node --test tests/` trap (that form fails with
  MODULE_NOT_FOUND) rather than leaving the reader to find it.
- **Scaffolded CI no longer runs twice per PR commit** (#126 item 2): `push` is filtered to `main`,
  as this repo's own workflow has been since 1.10.0 — the template just never caught up. Same
  coverage, half the Actions minutes, half the checks a human reads.
- **`--heal-stop-hook` is in `--help`** (#126 item 7b) — the managed block the script writes points
  users at a flag that `--help` didn't list, so anyone checking first concluded it didn't exist.
- **SKILL.md no longer describes pre-1.15.0 stop-hook behavior** (#126 item 7a): it claimed the
  corrected hook was "installed at user scope and auto-refreshed each session", which stopped being
  true when 1.15.0 made that consent-gated. An agent trusting it never ran `--heal-stop-hook` and
  never learned it had to — which is precisely how item 9 above reached a user.

### Added (repo-bootstrap → 1.15.1, #126)
- **Scaffolded CI pins Node for a JS repo** (#126 item 3) via `actions/setup-node`, reading
  `engines.node` when declared and defaulting to 22 — the suite runs `node --test`, whose semantics
  moved across 18/20/22, so inheriting the runner default was an unpinned dependency.
- **A Pages/deploy situational note** in the managed block (#126 item 5): scaffolding the workflow is
  ordinary work, but **Settings → Pages → Source: GitHub Actions is a human-only step**, handed back
  explicitly like the default-branch flip it parallels. A full `--pages` scaffold stays on the roadmap.

### Changed (repo-bootstrap → 1.15.1)
- **The feedback path leads with the tool that exists where this plugin is used** (#126 item 6).
  `gh` was the primary instruction and the MCP/web form the fallback — backwards, since
  repo-bootstrap's reason to exist is web sessions, where `gh` is absent. The web/MCP path now
  leads and carries a field skeleton (the structured issue form's dropdowns can't be populated by a
  freeform body); `gh` remains as the local-CLI shortcut.
- **SessionStart hook timeouts cut to 10s** in both plugins' `hooks.json`. The video hook's 120s
  budget existed for the static-build download it used to perform; since 1.15.0 it only detects and
  reports, so neither hook can stall a session start. (video-bug-analyzer carries the same change
  under its own 1.16.0 entry above.)

### Changed (CI)
- **`version-bump-guard` distinguishes released from unreleased versions.** Releases here are
  hand-cut tags, often days after the merge, so a version with no `v<ver>` tag is still mutable and
  further work can be folded into it; once tagged it is immutable and a change must bump. This keeps
  the guard's actual purpose — a *released* version must never change underneath an installed copy —
  while allowing the folding this release does.

## [1.15.0] - 2026-08-06

**The consent release.** A marketplace-review reading of these plugins found three things a
reviewer treats as disqualifying, and they were right: an unattended `sudo`, a silent write outside
the plugin directory, and an unverified binary download. All three are fixed by one rule — *nothing
privileged, global, or unverified happens without an explicit, per-invocation opt-in* — and the
capability itself is preserved behind that opt-in in every case. **repo-bootstrap +
video-bug-analyzer → 1.15.0.** Triage of #120/#121. MINOR (behavior changes; no flags removed).

### Changed — consent model (marketplace review)
- **No unattended `sudo`, ever.** `video-bug-analyzer`'s SessionStart hook ran
  `sudo apt-get install -y ffmpeg` automatically at every session start, and `extract-frames.sh` did
  the same on first use. The hook now **only detects and reports**; the extractor reports what's
  missing, names the exact commands, and stops. Installing on your behalf requires
  `VBA_ALLOW_INSTALL=1` on that invocation.
- **No silent writes outside the plugin directory.** `repo-bootstrap`'s SessionStart hook replaced
  `~/.claude/stop-hook-git-check.sh` on every session — the exact pattern plugin review flags. It now
  **reports** the stock hook and how to fix it; replacing it needs `bootstrap-repo.sh
  --heal-stop-hook` (new flag) or `PORTKA_HEAL_STOP_HOOK=1`. The corrected hook and its `.stock.bak`
  backup are unchanged. The one write the hook still makes by default — `git config` in the repo
  that itself commits `.claude/commit-identity` — is now documented in full and opt-out-able with
  `PORTKA_NO_IDENTITY=1`.
- **No unverified binaries.** The static-`ffmpeg` fallback is gated behind `VBA_ALLOW_DOWNLOAD=1`
  *and* checksum-verified: a `VBA_FFMPEG_SHA256` pin when you supply one, else the publisher's
  `.sha256`/`.md5` sibling (integrity, not provenance — stated as such). An archive with no
  obtainable checksum is **refused** unless `VBA_ALLOW_UNVERIFIED=1`. It installs into the plugin's
  own cache dir and says so; nothing system-wide is touched.
- **Full disclosure table in [SECURITY.md](./SECURITY.md#what-these-plugins-do-and-dont-do-on-your-machine)** —
  every side effect, its default, and its opt-in, in one read. The suite now asserts structurally
  that no shipped hook contains an executed `sudo`/package-manager/`curl` command, and behaviorally
  that the stop-hook is untouched without consent.

### Hardened (pre-merge adversarial review of this very release)
A five-dimension review of the first cut found that the consent model leaked in several places and
that the disclosure I had just written was **not true**. All fixed before merge:
- **`--portka-standard` still replaced the stop-hook with no flag.** Its default scope is `both`, so
  the canonical invocation wrote outside the plugin directory — exactly what SECURITY.md claimed
  never happens. It now NOTEs and points at `--heal-stop-hook`. SECURITY.md also gained an honest
  row for the `~/.claude/CLAUDE.md` + `settings.json` writes that `--scope user|both` performs.
- **A cached static build shadowed the system ffmpeg.** The cache dir was *prepended* to `PATH`
  every run, so an unverified binary a pre-1.15.0 version had downloaded kept executing in
  preference to the distro package. It is now appended (system ffmpeg wins) and its use is announced.
- **`$HOME` unset resolved the cache to world-writable `/tmp`** and executed whatever was there.
  There is no `/tmp` fallback any more.
- **Checksum verification was fragile and curl-only**: an uppercase or BSD-style
  (`SHA256 (file) = …`) digest produced a hard MISMATCH on a byte-identical archive, and on a
  wget-only host the publisher's checksum was never fetched (silently downgrading to "no checksum
  published"). Digests are now normalized and fetched with either downloader.
- **The two opt-ins were nested**: the *less* privileged capability (a verified build in the
  plugin's own cache) required granting the *more* privileged one first. They are independent now.
- **`--heal-stop-hook` ignored `--print-only`** (it really wrote), only ever healed `$HOME` while the
  hook reported three directories, and could overwrite a good `.stock.bak` on a second run.
- **A consented heal fanned out to other accounts' homes** (`/home/claude`, `/root`). It now writes
  only inside your `$HOME`; hooks found elsewhere are reported, not modified.
- **`PORTKA_HEAL_STOP_HOOK=0` counted as consent** (a bare `-n` test). `0`/`false`/`no`/`off` are off.
- **Two tests were false security.** The structural grep for `sudo`/`curl` missed most realistic
  idioms (`${#arr[@]}` even truncated the line at the `#`), and the extractor test passed on a build
  that printed the consent help and then installed anyway. Both are now **behavioral**: the hooks and
  the extractor run with sentinel shims ahead of `PATH`, and the assertion is that no installer or
  downloader was ever invoked — plus a positive test that the opt-in really does reach one.
- **Stale claims retracted**: the managed `CLAUDE.md` block still said the plugin "refreshes a stock
  `~/.claude/stop-hook-git-check.sh` automatically at session start" (so `standard-version.txt` moves
  to 1.15.0 and bootstrapped repos will be told to refresh), and the plugin/marketplace descriptions
  plus SKILL.md/INTEGRATE.md still advertised "auto-installs where the sandbox allows".

### Changed (video-bug-analyzer → 1.15.0, #121)
- **The `smoothness:` header is now `playback cadence:` — a measurement, not a verdict.** It was the
  first and only adjudicating line printed, before any frame existed, so "not choppy" read as "the
  video is fine" on a *frozen-state* bug report. It now leads neutrally and always ends with
  *"cadence only — says nothing about whether the CONTENT is correct: a frozen/wrong-state UI can
  render at a perfectly healthy rate."* (The 25-fps reading of a stuck render loop is identical to a
  healthy app's; the number cannot distinguish them.)
- **`--text` guidance reframed around "is any part of the answer in the chrome?"** rather than "is
  the UI text-heavy?" — an 11px button label or a selected-state pill decides many bugs on a clip
  that is not text-heavy by any description.

### Fixed (video-bug-analyzer → 1.15.0, #120)
- **`ffprobe` is now first-class.** An ffmpeg-only PATH (npm `ffmpeg-static`) passed the
  `command -v ffmpeg` check and then failed every ffprobe-backed mode (`--probe`, `--list-scenes`,
  `--pacing`, `--stutter`, `--compare-videos`, duration/orientation lookups). Both the hook and the
  extractor now detect that state specifically and name the fix (a distro package ships both).

## [1.14.1] - 2026-08-01

Field-report round from a full greenfield build (`cportka/design-a-home`, bootstrapped and shipped
in one hosted session): the contract held end-to-end, and the two friction points it surfaced are
fixed here. **repo-bootstrap → 1.14.1** (other plugins unchanged). Triage of #116/#117/#118. PATCH.

### Fixed (repo-bootstrap → 1.14.1)
- **`--identity` now applies to git config in the SAME run (#116).** The SessionStart hook could
  only help the *next* session — but the run that declares the identity is usually the one whose
  first commits land, so a fresh bootstrap left `user.email` on the harness default until someone
  read the CLAUDE.md fine print. Bootstrap now writes `user.name`/`user.email` immediately (from
  `--identity` or an existing `.claude/commit-identity`) and says so. Same guard as the hook: only
  when git config is unset or a `noreply@` harness default, so a deliberate identity is never
  clobbered; `--dry-run` states it would apply without touching anything. The hook's rule widened
  from the literal `noreply@anthropic.com` to any `noreply@` address, keeping the two symmetric (a
  personal `user@users.noreply.github.com` is unaffected — it doesn't start with `noreply@`).
- **A `VERSION` file shadowed by a manifest is no longer silent (#117).** Greenfield runs seed
  `VERSION`; when the repo later gains a `package.json`/`pyproject.toml`/`Cargo.toml`, that
  manifest wins detection and the leftover file is ignored — so bumping it kept CI green while
  shipping the old version everywhere. The scaffolded `tests/run-tests.sh` now **fails** when the
  two disagree and notes the redundancy when they agree, and bootstrap itself flags the file at
  detection time. (This was the deferred "all-present version sources should agree" item, #81.)
- **`--dry-run` lists the permission rules it would add (#117).** It printed the full
  `settings.json` but only a count for permissions — the one part of the preview you couldn't
  actually review. Each rule is now printed on its own `[dry-run]   + …` line.

### Hardened (pre-merge adversarial review)
- **A comment-only or empty `.claude/commit-identity` no longer aborts the run.** The new
  declaration read was an unguarded pipeline in a standalone assignment, so under
  `set -euo pipefail` an empty/comment-only file (a `--print-only` paste, a "# ask the owner" stub)
  killed bootstrap mid-run — leaving the repo with settings but no scaffold, no CI, and a bare
  non-zero exit. It now completes and NOTEs the missing declaration.
- **Bootstrapping a SUBDIRECTORY can't re-identify the parent repo.** `--is-inside-work-tree` is
  true for any subdir, so `--dir repo/sub --identity …` wrote the *enclosing* repo's git config.
  The apply now requires `--show-toplevel` to equal `--dir`.
- **The block stamp tracks the block, not the plugin.** A new
  `skills/repo-bootstrap/standard-version.txt` records the release in which the managed block TEXT
  last changed (still 1.14.0); bootstrap stamps it and the hook compares against it. Previously
  this 1.14.1 bump alone would have told *every* 1.14.0-bootstrapped repo to commit a refresh whose
  only diff is the stamp comment. Bump that file only when editing the block.
- Docs corrected where they still described next-session-only apply: `--help` for `--identity`, the
  plugin/marketplace descriptions, and the hook's header.

### Notes
- #118 (greenfield field report) needed no code change — the branch-pinned detection, superset
  test-runner contract, CI dedupe, `tests/cases/*.sh` extension point, and the workflow contract
  itself all behaved as designed on a real 3.5k-LOC project.

## [1.14.0] - 2026-07-30

The contract release: the bootstrap's job is restated as **one well-defined loop between the user,
Claude, and GitHub** — describe a feature or next step, and it's understood Claude branches fresh
from `main`, builds + tests fully, opens the PR, merges on CI green, and hands the link back for the
user to delete as confirmation. 1.13.0 fixed the authorship mechanics; 1.14.0 makes the contract
explicit, machine-checkable, and **self-updating** — because the recurring authorship pain traced to
pre-1.13 repos still running stale standard blocks with the plugin never enabled. Triage of
#112/#113/#114. **repo-bootstrap + video-bug-analyzer → 1.14.0** (evaluator/tab-chord unchanged at
1.13.0). MINOR.

### Added (repo-bootstrap → 1.14.0, #114 + user directive) — the contract, made durable
- **The managed `CLAUDE.md` block now leads with "The contract."** — the whole loop in one
  paragraph (branch fresh from `main` → build + test → PR → merge on green → hand back the link;
  deletion = confirmation; releasing + prod go/no-gos stay with the user), then "The loop, step by
  step", then **situational notes** (greenfield / branch-pinned / multi-repo) so the fine print
  reads once instead of interleaving every path. All prior guidance (prune step, push recipe,
  carve-out, feedback funnel, SemVer, identity rules) is preserved verbatim where tests assert it.
- **The block is version-stamped** (`<!-- portka-standard-version: X -->`, substituted from
  `plugin.json` at write time), and the SessionStart hook **flags a stale or stampless block** with
  the exact refresh command — so a repo bootstrapped at 1.9.0 finally *learns* about fixes instead
  of running an old standard forever (the #109-recurrence root cause).
- **Committed `.claude/commit-identity`** ("Name <email>") is the contract's identity source.
  `--identity "Name <email>"` declares it (validated; exit 2 on garbage); with no flag an existing
  file is kept, else it's **seeded from the repo's own git config** (never a `noreply@` harness
  default). The SessionStart hook (now `hooks/portka-session-start.sh`, replacing
  `refresh-stop-hook.sh`) **auto-applies it to git config** each session when identity is unset or
  the hosted `noreply@anthropic.com` default — the end of per-session identity setup; a
  deliberately different local identity is left alone. Stop-hook healing (1.13.0) is job 2 of the
  same hook.
- **`--portka-standard` auto-enables the repo-bootstrap plugin itself** in the settings it writes —
  bootstrapped repos previously never loaded the plugin, so they never received the healer/refresh
  hooks.
- **SKILL.md documents the unattended default** (`--portka-standard --scope project --ci` +
  `--identity` when known) so an autonomous session doesn't stall on "ask which plugins" (#114.5).

### Fixed (repo-bootstrap → 1.14.0, #114)
- **The branch-rename recipe no longer fires when `main` already exists** (#114.1/.3). On a
  branch-pinned session (hosted web) the old "you're not on main → rename this branch to main"
  advice was actively dangerous — following it would push the pinned feature branch AS `main`. Now:
  `main` (local or remote) existing → a NOTE that the branch-pinned flow applies (work here, PR,
  merge on green), no rename; unborn/local-only repos still get the rename; `--dry-run` resolves
  the same conditions to the same outcome instead of always printing the recipe.
- **`--portka-standard --ci` in one run is self-aware** (#114.2): the CI-collision message now says
  it's *using the `validate.yml` written above* (which already runs `tests/run-tests.sh`) instead
  of warning about its own workflow as a colliding foreign one.
- **A greenfield repo with a README but no `**Version:**` line gets the third sync point
  inserted** under the first H1 (#114.4) — previously the suite's README check just never engaged.
- **The classifier-refusal warning is calmer** (#114.5): the settings-write fallback is stated as
  a note (human-run `/plugin` commands aren't permission-gated), not an alarming failure.

### Added (video-bug-analyzer → 1.14.0, #112/#113)
- **`--unique` — the distinct-poses extractor.** Keep ONLY frames whose content changed
  (mpdecimate survivors) as `uniq_*.png`, print a `frame,t` CSV, and end with a cadence verdict
  ("region content changes every ~66 ms ≈ 15.2 fps; 12 unique frames over 3.1s"). Answers "how
  many poses does this animation actually have, and how fast does it really run?" in one pass —
  previously triangulated across `--stutter` + `--motion --crop` + eyeballing a burst (#113).
  Crop applies BEFORE dedup so a busy background can't defeat it; honors
  `--crop`/`--edge`/`--start`/`--end`/`--t0`; 200-frame cap stated when hit.
- **`--edge side:px` — a coord-free crop for screen-edge questions** ("is content cut off at the
  right edge?"): `right:60` → the rightmost 60px band, built from ffmpeg's own `iw`/`ih` (no probe
  arithmetic), feeding every mode `--crop` feeds — `--stack --edge right:60` is the edge-band
  time-stack (#112). Mutually exclusive with `--crop`; validated (exit 2 on bad side/px). The
  conversion resolves *before* `--stack`'s needs-a-crop check so the pairing it exists for works.
- **A 0-frame extraction now warns with the likely cause** — per mode: the `--start/--end` window
  too tight for `--fps` / past EOF, `--timestamps` past the clip or `--window` too narrow, or no
  scene cuts above `--scene` — instead of exiting silently as if it succeeded (#113).
- **Contact sheets end with a tile→source mapping footer** (tile px × factor = `--crop` coords;
  tile N → t) closing the sheet → zoom loop without probe arithmetic; on cropped or scene-driven
  sheets the parts that would mislead (full-width ratio, fixed-fps times) are replaced with the
  right guidance (#113).
- **Portrait + `--text` drops to `--cols 1`** (even 640px tiles in 2 portrait columns left ~13px
  phone-UI text illegible); an explicit `--cols` always wins (#112).
- **Both palette modes state the lossy-capture caveat** (yuv420 chroma subsampling shifts
  saturated colours) and SKILL.md gains the art-reference steer: palette hexes from a compressed
  capture are approximate — ask for the source asset for exact colours; lead "match this
  animation" requests with `--unique` (#113).

### Hardened (pre-merge adversarial review — findings fixed before this release shipped)
- **SessionStart hook:** resolves the repo *top* so identity/staleness work from a subdirectory;
  only claims "applied" when the git-config writes actually land (else prints the set-it-by-hand
  fallback); rejects a nameless `<email>` declaration; compares version stamps on the
  `MAJOR.MINOR.PATCH` base so a `-rc` suffix can't invert the staleness order; and honors
  `PORTKA_HOOK_DIRS` so the test suite can never rewrite a real environment's stop-hook (the
  suite's own run had healed this sandbox's live hook through the hardcoded `/root` path).
- **bootstrap:** `--identity` without `--portka-standard` is a loud exit 2 (it was silently
  ignored, validation and all) and the value is validated up front + printed by `--print-only`;
  main-exists detection covers **any** remote's `main`, and an unborn *orphan* branch beside an
  existing `main` (`git checkout --orphan gh-pages`) is left alone instead of having HEAD
  re-pointed onto `main`; the greenfield rename recipe now leads with a `git ls-remote` guard (a
  single-branch clone can hide a server-side `main`); the version-stamp read can't abort a
  vendored copy under `set -e`; the README insert preserves CRLF endings and its dry-run resolves
  the no-H1 case to the same NOTE as the real run; the managed block tells agents to **ask the
  owner** when no `.claude/commit-identity` exists yet.
- **video `--unique`:** the CSV/verdict reconcile to the files actually written at the 200 cap
  (showinfo logs a few pts past `-frames:v`), and a hard ffmpeg failure (e.g. an `--edge` band
  wider than the frame) surfaces with the real error instead of reading as "static region". The
  contact mapping footer prints only on whole-frame sheets — cropped sheets get a
  region-coordinates note, scene-driven sheets drop the fixed-fps time formula.

## [1.13.0] - 2026-07-22

The authorship-fix + audit release: a persistent end to the per-turn "squash-merge flagged as
unverified authorship" false positive (#109/#98), triage of #107/#108/#110, and a whole-repo
efficiency/token/docs audit (three parallel review agents; findings verified before applying).
**All four plugins → 1.13.0.** MINOR.

### Added (repo-bootstrap → 1.13.0, #109/#98) — the persistent authorship fix
- **A corrected `stop-hook-git-check.sh` ships with the plugin** (`skills/repo-bootstrap/scripts/`).
  The stock hosted Stop hook diffs `origin/<branch>..HEAD`; after the standard's merge →
  branch-restart cycle the deleted branch's remote-tracking ref lingers (refspec-scoped fetches
  never prune it), so that stale range spans **GitHub's own squash-merge commit** — flagged as
  "unverified authorship" with a rewrite-it suggestion, every turn (#109's verified root cause).
  The corrected edition scopes every check to commits **unpushed AND unmerged** (`HEAD --not
  <upstream> <default>` — one `--not`, which toggles), reads the expected identity from the repo's
  **declared** `git config` (never a hardcoded `noreply@anthropic.com`), treats signatures as
  informational when signing is unusable (empty/stub keys; squash-merges discard branch sigs
  anyway), and never suggests rewriting pushed/merged history.
- **A SessionStart hook auto-heals the stock hook each session.** Hosted containers re-provision
  `~/.claude` (direct edits don't persist — #109 verified a mid-session revert), so the plugin's
  `hooks/refresh-stop-hook.sh` replaces a recognizably-STOCK hook with the corrected edition at
  session start (backup kept; custom hooks untouched). `--portka-standard` (user scope) installs
  or refreshes it too.
- **The standard's branch-pinned note now carries the no-hook-needed fix:** `git remote prune
  origin` after each restart (kills the stale ref so even the stock hook goes quiet), the matching
  push recipe (auto-deleted branch → plain `git push -u` recreates; `--force-with-lease` only when
  the branch persists), and a Commit-identity note that a hook's hardcoded identity never overrides
  the declared one.

### Added (video-bug-analyzer → 1.13.0, #108)
- **`--content-revert` — the non-monotonic-content detector.** The third failure axis: `--stutter`
  reads timing, `--stall` reads "nothing changes"; this flags content going BACKWARD — an element
  present in frame N vanishes and REAPPEARS within `--revert-window` s (default 1.5): a transcript
  dropping words then restoring them. A→B→A on small grayscale frame signatures with hysteresis;
  samples at 10 fps by default (sub-second transients; explicit `--fps` wins); honors
  `--crop`/`--start`/`--end`/`--t0`. Token-level (OCR word-set) detection is on the roadmap.

### Changed (app-website-evaluator → 1.13.0, #107/#110)
- **Localhost eval no longer drags Security (#107).** `--url http://localhost|127.0.0.1|::1` is a
  local eval of (usually) a prod site — plain-http and missing HSTS there are artifacts of the
  local server, now INFO ("verify on the deployed origin") and excluded from scoring; a non-local
  `http://` URL still FAILs.
- **The `strict-dynamic` trap is flagged (#110).** Under `'strict-dynamic'`, browsers IGNORE
  `'self'`/scheme/host entries in `script-src` — a policy listing a third-party SDK host next to it
  looks right but the entry is inert, and the SDK can silently fail to load. That combination now
  WARNs (nonce the loader; verify each external script loads); a clean nonce-only strict-dynamic
  policy reads INFO.

### Changed (audit round — token/context, docs, CI, suite)
- **Skills slimmed where agents pay per session:** the video `reference.md` rewritten 296 → ~110
  lines (syntax/defaults live in `--help` alone now; interpretation guides + misread traps stay),
  its SKILL.md router gained the missing `--stall`/`--whiteout`/`--content-revert`/`--t0` rows
  (the 1.11–1.13 features were unreachable from the in-context docs), and the evaluator /
  tab-chord / repo-bootstrap SKILL.mds dropped ~800 tokens of `--help` duplication. Frontmatter
  descriptions tightened for sharper skill triggering.
- **Plugin metadata unified:** all four `plugin.json` descriptions cut to ~35–40 words,
  `marketplace.json` now MIRRORS them byte-for-byte (they had drifted apart) and carries the
  homepage/repository/license/keywords the distribution playbook mandates; the suite enforces
  parity so they can't drift again.
- **Docs de-drifted:** `docs/HANDOFF.md` step 4 now carries the production-cutover carve-out
  (it contradicted the 1.12.0 standard), its state section is stamped per release (a RELEASING.md
  checklist step now demands it), rotting line-count anchors removed; README's hand-enumerated
  mode list replaced with a pointer; RELEASING.md is honest that `claude plugin validate --strict`
  is a manual gate (CI lacks the CLI); IMPROVEMENTS.md is forward-looking-only again.
- **CI + suite faster/safer:** `validate.yml` gains `concurrency` (superseded runs cancel — the
  branch-restart loop force-pushes routinely) and `timeout-minutes`; the suite's shellcheck section
  runs per-file checks concurrently (~9s saved/run) and a duplicated `--occupancy` invocation
  captures both streams in one run. `publish.sh --release` no longer `gh release create`s directly
  (it raced release.yml, the single notes authority) — it prints the tag commands.

### Deferred to IMPROVEMENTS.md (with issue refs)
- Token-level `--content-revert` + auto-FPS-boost (#108); CI apt caching + pinned shellcheck +
  `plugin validate --strict` in CI; a further `--help` trim; evaluator fixture reuse in the suite;
  runtime CSP verification (#110) and the CSS waterfall gap (#97).

## [1.12.1] - 2026-07-21

A focused fix from a field report. **video-bug-analyzer → 1.12.1** (other plugins unchanged). PATCH.

### Fixed (video-bug-analyzer → 1.12.1, #105)
- **The `smoothness:` header no longer false-alarms "likely choppy" on a static UI/text recording.** A
  low effective-vs-nominal frame rate (e.g. `43 fps vs 120 fps`) on a mostly-static screen recording is
  almost all *duplicate* frames (nothing is moving), not *dropped* ones — but the header lumped
  "dropped/duplicated" together and concluded "likely choppy", which could send someone chasing a
  stutter that isn't there. The one genuinely ambiguous verdict now runs a cheap, **gated** motion probe
  (a downscaled, low-fps, frame-capped `tblend` sample — so most runs never pay for it): when
  inter-frame motion is low it reframes as *"~N% duplicate frames on a mostly-static capture … a high
  duplicate ratio is expected here, not choppy"* and points at `--motion`/`--stall`; genuine
  motion-with-a-shortfall still reads "likely choppy". The high-refresh (#83) and VFR-timebase (#89)
  verdicts are unchanged, and if the probe can't run the old verdict is kept.

## [1.12.0] - 2026-07-20

A triage round from four field reports: two new video failure-mode detectors, a production-cutover
carve-out for the standard, a JS-repo test-drift fix, and evaluator grading nuance. **video-bug-analyzer,
repo-bootstrap, and app-website-evaluator → 1.12.0** (tab-chord-formatter unchanged at 1.10.0). MINOR:
two new features, a standard/onboarding pass, and scoring refinements.

### Added (video-bug-analyzer → 1.12.0, #102)
- **`--stall` — hang / loop / dead-canvas detector.** The counterpart to `--stutter`: where `--stutter`
  finds freezes *during* motion, `--stall` finds the opposite — a span where *nothing* changes for
  `>= --stall-min` seconds (a boot hang, a dead canvas, an infinite splash/CSS-overlay loop). A fully
  static clip reads as "smooth" to a jank detector but is actually hung; this pass names it with a
  one-line `STALL` verdict. Reuses the `--motion` machinery (per-frame inter-frame delta); `--stall-thresh`
  tunes the near-identical cutoff. Honors `--crop`/`--start`/`--end`/`--t0`.
- **`--whiteout` — blown-highlight (+ black-dropout) detector.** The companion to `--blackdetect` for the
  bright extreme: reads each frame's mean luma and reports spans at/above `--white-thresh` (a merge/flash
  whiteout that blows out a small viewport) or at/below the black cutoff (a dropout), each with
  start/end/duration/peak. `--white-min` tunes the span. Honors `--crop`/`--start`/`--end`/`--t0`.

### Changed (repo-bootstrap → 1.12.0, #103/#100) — the Portka standard + JS-repo scaffold
- **Production-cutover carve-out to step 4 (#103).** "Merge on green" now carves out
  **outward-facing/irreversible** merges — a first prod release, an auth/provider cutover, a coupled
  multi-service deploy: hand back the green PR for the owner's go/no-go instead of auto-merging. This
  mirrors the harness's "confirm first for hard-to-reverse/outward-facing actions" rule and any repo
  `HANDOFF.md` asking for preview validation.
- **Multi-repo-session note (#103).** Step 2 now spells out that the per-repo steps apply per repo when a
  session spans several repos you own — each gets its own branch/PR, and merges are coordinated, not fired
  the instant each is green.
- **Scaffolded `run-tests.sh` runs the native suite fail-closed (#100).** For a JS/Python repo, the
  generated bash suite (what CI invokes) now also runs `node --test` / `pytest` and fails closed — so the
  bash suite is a *superset* of `npm test` and the two can't drift green-here / red-there. Skipped with a
  note when the toolchain isn't installed, so a docs/bash-only repo is unaffected.
- **Pre-1.0 cadence one-liner (#100).** The SemVer section now explains the `0.MINOR.PATCH` phase and that
  `1.0.0` marks the first stable/published release.

### Changed (app-website-evaluator → 1.12.0, #101) — grading nuance
- **CSP `'unsafe-inline'` is flagged.** A `<meta>`/header CSP is still credited, but a `script-src`/
  `default-src` with `'unsafe-inline'` now warns — present-but-weak isn't mistaken for strong.
- **Reachability honesty in offline modes.** An INFO notes that `og:image`/`canonical` are checked for
  *presence*, not that their URLs resolve — re-run with `--url` after deploy to confirm.
- **A missing `robots.txt` is now WARN, not FAIL.** It's advisory (crawlers default to allow-all), so a
  2-page static site is no longer graded down as if crawling were blocked — matching `sitemap.xml`.

### Fixed (pre-merge adversarial review — caught before this shipped)
- **Scaffolded native Python runner no longer false-greens a pytest-style suite.** When `pytest` wasn't
  installed, the fallback `unittest discover` silently ignored bare `def test_*()` functions and printed
  "OK" on 0 collected — a green-here/red-there hole in the very drift-guard #100 added. It now prefers a
  real `pytest` (via the module), and the `unittest` fallback only counts as a pass when it actually ran a
  test; otherwise it emits a visible note. JS discovery was likewise widened to let `node --test` find
  tests beyond `tests/*.mjs`.
- **`--stall`/`--motion` no longer drop the first inter-frame delta.** `tblend` on modern ffmpeg emits
  `N-1` frames whose first output *is* a real difference (not a passthrough), so the old `n==0` skip lost a
  sample — starting a stall a frame late and undercounting it at the `--stall-min` boundary. Fixed in both.
- **CSP `unsafe-inline` warning is now script-src-aware.** `script-src` falls back to `default-src` only
  when absent, so a loose `default-src 'unsafe-inline'` with a locked-down `script-src` no longer over-warns.

### Deferred to IMPROVEMENTS.md
- video `--app-crop`/`--concat` (#96), still open.
- repo-bootstrap: cross-check an in-code `VERSION` export (#100), and the GitHub Pages branch-deploy vs
  Actions-deploy fork note (#100, alongside the `--pages` idea).
- evaluator: source-derivable perf signals to lift `--dir` Perf off `n/a` (oversized inline data, etc.)
  (#101), and AEO `ItemList`/`CreativeWork` for portfolios (#97).

## [1.11.0] - 2026-07-17

A triage round from three field reports: multi-part session timelines for the video analyzer,
render-blocking CSS in the evaluator, and the hosted-session documentation seams + commit-identity
convention the Portka standard was missing. **video-bug-analyzer, app-website-evaluator, and
repo-bootstrap → 1.11.0** (tab-chord-formatter unchanged at 1.10.0). MINOR: two new features, a
doc/onboarding pass, and a dry-run correctness fix.

### Added (video-bug-analyzer → 1.11.0, #96)
- **`--t0 <sec|mm:ss>` — offset every reported timestamp into a session's own clock.** Long captures
  get split into parts ("first 30s" / "after 30s"), and analyzing part 2 alone prints times relative
  to *its* start — so correlating "freeze @14.7s of part 2" with the session's perf marks meant manual
  offset arithmetic (and a mistake risk). `--t0 30` relabels the whole report — the `--stutter`/
  `--cadence` verdict, freeze gaps, choppiest windows, `--pacing` hitches, and the `--timestamps`
  on-frame label — into session time (@44.7s), so it lines up with `--marks` given in session time.
  It relabels only; the ffmpeg seek stays `--start`-driven. Accepts `SS`/`MM:SS`/`HH:MM:SS`; rejects
  garbage with a clean exit 2.

### Added (app-website-evaluator → 1.11.0, #97)
- **Render-blocking stylesheets are now flagged, not just scripts.** A `<link rel="stylesheet">`
  blocks first paint until fetched *and* parsed; a cross-origin one (the classic being a Google Fonts
  link) is the worst case — it adds DNS+TLS+fetch to another host on the critical path. The
  Performance section now warns on cross-origin render-blocking stylesheets (self-host or preconnect
  + `media="print"` swap) and on same-origin blocking CSS (inline critical, defer the rest), while a
  `media="print"` swap and preload/prefetch rels are correctly treated as non-blocking.

### Changed (repo-bootstrap → 1.11.0, #97/#98) — the Portka standard's hosted-session seams
- **Greenfield `main` callout (#97).** Step 1 now says `main` must exist and be the *default* branch
  before anything else — GitHub Pages' environment protection and the delete-the-branch confirmation
  signal both depend on it — and that flipping the default is a Settings-only, human step.
- **Pinned-branch restart-per-cycle (#97).** The branch-pinned note now spells out the real pattern:
  restart the one pinned branch from `origin/main` after each merge, with `--force-with-lease` routine.
- **Confirmation-signal caveat (#97).** Step 5 notes the delete-the-branch signal only fires *between*
  sessions when a single branch name is reused — don't wait on it mid-session.
- **`gh`-less feedback fallback (#97, third occurrence w/ #92).** The feedback snippet now points web
  sessions at the GitHub MCP tools / the New issue → Plugin feedback form when there's no `gh` CLI.
- **Commit-identity convention (#98).** A new "Commit identity" section in the standard's template
  tells agents to configure `user.name`/`user.email` from the repo's declared identity before the
  first commit, and never to rewrite GitHub's own squash-merge commit to "fix" authorship. This
  repo's concrete identity (`Chris Portka <chrisportka@gmail.com>`) is declared in its specifics.

### Fixed (repo-bootstrap → 1.11.0, #97 con 5/6)
- **`--dry-run` now states what the real run would do.** It previously printed "would write
  `tests/run-tests.sh`" even when the real run would skip an existing file — forcing a defensive
  git-diff pass. Dry-run now mirrors the real outcome (leave-as-is / skip existing CI / existing-CI
  detected) across the test runner, `validate.yml`, the native `.mjs`/`.py` sync tests, and
  `portka-standard.yml`.
- **Dead `.mjs` artifact note.** On a repo whose `test` script already runs a bash suite, the
  scaffolded `version-sync.test.mjs` won't run via `npm test`; the "leaving it" message now says so.

### Fixed (pre-merge adversarial review — real gaps it surfaced)
- **`--t0` now actually relabels `--pacing` and the `--timestamps` on-frame label.** The help/CHANGELOG
  promised `--t0` covered every reported time, but `run_pacing()` and the `--timestamps` burn-in still
  printed video-local time. `--pacing` reads whole-file pts (it ignores `--start`), so it shifts by
  `T0` only; the `--timestamps` label seeks to its own burst start, so it shifts by `bstart + T0` — the
  seek stays put in both.
- **Evaluator: a `rel="preload"` async-CSS swap is no longer mis-flagged.** The `this.rel='stylesheet'`
  inside an `onload=""` was matched as a render-blocking stylesheet; `rel` is now matched as a real
  attribute (whitespace-led), so the genuinely non-blocking loadCSS pattern is left alone.
- **Bootstrap `--dry-run` no longer over-promises `portka-standard.yml` when `--ci` is combined.** With
  both flags, the real run writes `validate.yml` first and then skips `portka-standard.yml`; the dry-run
  now counts that and says "would NOT add portka-standard.yml" to match.

### Deferred to IMPROVEMENTS.md
- video `--app-crop` (mobile-chrome auto-crop via per-row temporal variance) and `--concat`
  (multi-part single timeline, VFR splice) — #96.
- evaluator AEO `ItemList`/`CreativeWork` suggestions for portfolio sites — #97.
- stop-hook exemptions (squash-merge commits, declared-identity read, unsigned-as-INFO) — #98: the
  hook is a global `~/.claude/` file, out of this repo's scope; the standard now documents the
  intent so an agent declines the hook's bad suggestions even before the hook itself is updated.

## [1.10.0] - 2026-07-16

The handoff release: triage of #94 plus a whole-repo handoff-readiness review (a multi-agent pass
over every plugin, the suite, CI, and docs — findings verified against the code before applying).
**All four plugins → 1.10.0.** MINOR: one new feature, three real bug fixes the review surfaced,
and comment/test/doc tightening throughout.

### Added (video-bug-analyzer → 1.10.0, #94)
- **`--marks <file>` — correlate the app's own instrumentation with the freeze timeline.** The one
  manual step left in every real triage round was matching analyzer-detected freezes against the
  app's `performance.mark` data by hand. `--stutter --marks perf.json` takes a JSON array of
  `{name, tMs, durMs?}` entries (ms, video clock) and annotates both the verdict and each freeze-gap
  line with the best-aligned mark — *"1000 ms freeze @1.00s — aligns with mark 'fullCompile'
  (starts 0.95s, 330 ms)"* — collapsing the diagnose-verify loop to a single read. A mark aligns
  when its span overlaps the freeze or ends within 0.5s of its start; best = most overlap, then
  nearest. Malformed/missing sidecars are a clean exit 2; `--marks` without `--stutter` errors.

### Fixed (handoff review — real bugs it surfaced)
- **tab-chord-formatter: the paste-from-web tag strip ate `<12>` guitar harmonic notation** (any
  `<...>` was treated as HTML). Tag names must start with a letter — harmonics now survive, real
  HTML still strips.
- **tab-chord-formatter: the documented form-feed songbook separator never worked in the print
  pipeline** — cleanup's `rstrip()` ate the lone `\f` (form feed is whitespace to Python) before
  `split_songs` ran, so a two-song book rendered as one. Preserved now; also `--mode` typos error
  instead of silently switching modes, and the duplicate `("prechorus", "prechorus")` literal is
  gone.
- **video-bug-analyzer: `run_palette` still used a stale pre-1.8.0 PPM parser** (no 16-bit
  handling — a 10-bit source printed garbage hexes). Deduplicated onto the hardened `_ppm_hexes`;
  output format unchanged.
- **Portability:** the last `mapfile` in each of `extract-frames.sh` and `bootstrap-repo.sh`
  replaced with `while read` (macOS system bash is 3.2), and the evaluator's `<title>` extraction
  no longer uses sed's GNU-only `I` flag (BSD sed errored).

### Changed (CI)
- **`validate.yml`'s `push` trigger is restricted to `main`.** An unrestricted `push:` ran every
  PR twice (both events) and made `version-bump-guard`'s push-event base (`HEAD^`) go red on any
  multi-commit PR whose later commit touched a plugin without re-bumping — the false positive that
  forced branch squashing. PR branches now run once (the thorough diff-vs-base check); pushes to
  `main` keep post-merge validation.

### Added (repo)
- **[docs/HANDOFF.md](./docs/HANDOFF.md)** — the read-this-first maintainer handoff: what the repo
  is, how work flows (the Portka standard), the versioning invariant and where it's enforced, test
  conventions, the sharp edges (Pages flakes, the egress proxy, bash 3.2/`set -u` array gotchas,
  the ffmpeg subtleties), and the state at handoff.
- Why-comments at every spot the review flagged as session-history-only knowledge: the evaluator's
  `weight_for`↔`sec` byte-match contract (now also CI-enforced by a test), the suite's deliberate
  no-`set -e` and the bash-3.2 exit-0 guard, `--loop-check`'s verdict bands, bootstrap's twin
  `detect_version` implementations, `NO_WRITE` vs `DRY_RUN` convention, the `VBA_MARKETPLACE_JSON`
  name, and the title-regex looseness in the tab formatter. The suite header now describes the
  whole suite; the dogfood gate fails (not vanishes) if the evaluator moves.

### Tests
- New coverage: `--marks` alignment (right mark chosen, unrelated one ignored; guards); the
  form-feed songbook split; `<12>` harmonic preservation; `--no-dedent` + `--mode` validation;
  `--auto-update`'s merge invariant; `--scope user` scoping; and the evaluator label↔weight sync.
  Suite: 234 passed, 0 failed, 1 skipped.

## [1.9.0] - 2026-07-15

Triage of four field reports (#89, #90, #91, #92 + the kevin-website default-branch finding) and one
review nit carried from 1.8.0. `app-website-evaluator`, `video-bug-analyzer`, and `repo-bootstrap`
all → 1.9.0 (`tab-chord-formatter` stays 1.2.0). MINOR: fixes + additive behavior, all
backward-compatible.

### Fixed (app-website-evaluator → 1.9.0, #90)
- **"UNSCORED: unbound variable" on a fully-scored run.** The scorecard arrays were `declare -a`'d
  but `UNSCORED` only ever gained elements when a dimension was *n/a* — on a fully-assembled site
  where every dimension scores, `${#UNSCORED[@]}` under `set -u` errored (bash 5.2). All four arrays
  are now initialized empty-but-set. Every prior test fixture left ≥1 dimension unscored, which is
  how it slipped through — a fully-scored regression fixture now guards it.

### Added (app-website-evaluator → 1.9.0, #91)
- **Filtered-proxy honesty: probe misses downgrade to INFO.** When the page GET itself fails (the
  "network is filtered" signal), a non-200 on robots.txt/sitemap.xml is ambiguous — a genuine 404 or
  the proxy — so those misses now report `INFO could not verify` instead of FAIL, and a note says
  why. A 200 still credits (a filter can't fake it). No more chasing a robots.txt the repo ships.
- **`--url` + `--html` hybrid.** Score the HTML you already fetched *while* running the live origin
  probes (headers, robots/sitemap/security.txt) — one run, one honest scorecard, instead of two runs
  mentally merged. `--headers` still pairs with `--html`-only; `--dir` combines with neither.
- **The header-fetch recipe is surfaced.** The script's UA'd `curl -sSI` often passes filters a bare
  curl doesn't; when the page GET fails but the header fetch worked, the exact reusable command is
  printed (and documented in `--help`) for `--html --headers` composition.
- Docs: a template-vs-built nuance note (evaluate `dist/`, not a Vite/webpack source template).
  Deferred → IMPROVEMENTS: the "snippet-hijack" heuristic (#91 item 5).

### Fixed (video-bug-analyzer → 1.9.0, #89)
- **VFR nominal-fps red herring.** macOS screen recordings carry `r_frame_rate` 240/1 as a
  *timebase*; the smoothness banner compared against it and called a healthy ~47 fps control clip
  "~80% dropped — likely choppy". A nominal ≥ 200 with plausible content fps now reads *"VFR/high-
  refresh capture: nominal 240 is the container timebase, not a target"* — while real display
  refreshes (90/120/144) keep the existing jank warnings (#83's contract is regression-tested).
- **`--stutter` now leads with a one-line verdict** — the worst freeze + median window fps (the
  actionable read), e.g. `verdict: 1133 ms freeze @2.85s; ~44 fps median otherwise` — instead of
  burying the freeze list at the bottom. The cadence headline flags a VFR timebase too.
- **`--freeze-min <sec>`** tunes the freeze-gap threshold (default 0.1s) — raise it to mute the
  ~100 ms borderline gaps a healthy 40–50 fps VFR capture produces.
- **Naming aligned:** `--stutter` is the primary name everywhere (README, SKILL table, report
  header "Stutter (cadence):"); `--cadence`/`--fps-drops` remain aliases.
- `reference.md` gains the **two-feature offset recipe** (constrain the second fit to an annulus
  around the first feature — unrelated same-hue pixels otherwise poison it); a built-in
  `--track-color` is deferred → IMPROVEMENTS.

### Fixed (video-bug-analyzer → 1.9.0, #85 review nit)
- `--palette --segments N` **without** `--over-time` now errors with the correct invocation instead
  of silently ignoring `--segments` (the wrong-mode footgun from the other direction).

### Added (repo-bootstrap → 1.9.0, kevin-website field report)
- **Default-branch normalization.** The standard assumes `main` (the workflow says "Update `main`
  first"), but a fresh `git init` can leave a repo on `master` — and the standard silently never
  engages. `--portka-standard` now renames the branch to `main` when it can't break anything (an
  unborn branch, or a repo with no remote), prints the exact migration commands when a remote
  exists (`git branch -m` + `git push -u` + `gh repo edit --default-branch main`), and hints
  `git init -b main` for a non-git dir. Dry-run aware.

### Changed (feedback form, #92)
- The **Plugin feedback** dropdown gains *"multiple plugins / cross-cutting"* so a field report
  spanning plugins doesn't have to mis-file under one (the form's one-plugin limit was itself the
  #92 meta-feedback). The form-sync test knows both escape options.

### Tests
- New coverage: the fully-scored #90 fixture (no unbound error, unstarred grade); filtered-proxy
  INFO downgrade + header-recipe hint; the `--url --html` hybrid; input-combo guards; the VFR
  240-timebase banner (with the #83 120 Hz contract still asserted); the `--stutter` verdict-first
  ordering; `--freeze-min` (raises threshold, rejects non-numbers); the `--segments` guard; and
  branch normalization (unborn `master` renamed; pushed `master` untouched + exact commands).
  Suite: 227 passed, 0 failed, 1 skipped.

## [1.8.0] - 2026-07-10

Triage of #85 — `video-bug-analyzer` as an art/aesthetic-reference tool (mining a library of animated
GIF loops for palette + motion). `video-bug-analyzer` → 1.8.0 (`repo-bootstrap` and
`app-website-evaluator` stay 1.7.0, `tab-chord-formatter` 1.2.0). MINOR: two new analysis modes, both
built on existing plumbing, plus a framing tweak.

### Added (video-bug-analyzer → 1.8.0, #85)
- **`--palette --over-time` — the colour *arc*, not one flattened ramp.** A seamless art loop often
  sweeps through very different colour states (powder-blue → magenta/cyan → back); a single dominant
  palette hides that. `--over-time` splits the clip into N windows (`--segments`, default 8) and prints
  each window's palette as `t<sec>  #hex #hex …`, so the colour *journey* is visible. Reuses
  `palettegen` per window + the existing PPM swatch reader; honors `--colors`, `--start`/`--end`.
- **`--loop-check` — is this a clean *seamless* loop?** Reports the **mean absolute pixel difference**
  between the first and last frame (0 = identical wrap; <1% "loops cleanly", <4% near-seamless, else a
  visible seam) and writes a `loopcheck.png` strip (first │ last) so the seam is visible. Built on the
  PPM reader + the `--strip` hstack. Broadly useful to anyone making loops, GIFs, or shader toys.
- **"Also useful for" framing (#85 item 5, echoing #14).** The header/README/marketplace now call out
  the non-bug uses — art/colour reference, asset/QA — and that **GIF input works on every mode**, so
  the tool surfaces for an aesthetic-reference task, not just "bug/glitch/crash".

### Deferred to [IMPROVEMENTS.md](./IMPROVEMENTS.md)
- `--montage a.gif,b.gif,…` — an N-way library survey (one representative tile per input), for
  eyeballing a whole collection at once (distinct from the pairwise `--compare-videos`).
- `--palette` (and `--over-time`) as an SVG/PNG **swatch sheet** artifact, not just hex text.

### Pre-merge adversarial review hardening
A multi-agent review of the new ffmpeg/python code caught several real edge cases, all fixed:
- **A window that decodes zero video frames no longer fabricates a stale palette** (the `-y` fix
  wasn't enough — ffmpeg's image muxer opens lazily, so the prior window's file survived): the span
  is clamped to the **video** stream duration and `win.ppm` is removed before each window.
- **A clip whose audio outlasts its video** no longer sends `--loop-check`'s tail seek into an
  audio-only region (a false "could not extract" error): both modes use the **video** stream
  duration, not `format=duration`.
- **A 10-bit/HDR source** (ffmpeg emits a 16-bit `rgb48be` PPM) is read correctly — `-pix_fmt rgb24`
  on frame grabs plus a parser that takes the high byte of each 16-bit sample — instead of garbage
  hex / a diff that ignores half the frame.
- A first/last frame **size mismatch** (a mid-clip resize) is reported as such rather than diffing
  misaligned pixels; a truncated/malformed PPM header no longer crashes the parser; `--segments` is
  capped at 200; and every ffmpeg write uses `-y -nostdin`.

### Tests
- New coverage: `--palette --over-time` prints a per-window arc whose windows genuinely **differ** (a
  regression guard for the stale-frame bug); `--loop-check` calls a static clip a clean loop (+ writes
  the strip) and a hue-sweeping clip a seam; a clip whose **audio outlasts its video** survives both
  modes (no stale rows, no false error); `--over-time` without `--palette` exits 2; and both dry-runs
  print their commands. Suite: 217 passed, 0 failed, 1 skipped.

## [1.7.0] - 2026-07-10

Triage of #86 (two independent cold-start field reports on the Portka standard). `repo-bootstrap` →
1.7.0 and `app-website-evaluator` → 1.7.0 (`video-bug-analyzer` stays 1.6.0, `tab-chord-formatter`
1.2.0). MINOR: a load-bearing standard-text fix + a new crawlability caveat, both backward-compatible.

### Fixed (repo-bootstrap → 1.7.0, #86) — the standard now drives the PR → merge flow hands-off
1.6.0's branch-pinned note (*"open the PR … and stop at step 3; a human merges"*) both **contradicted
step 4** (*"merge the PR automatically"*) and left the hosted harness's *"don't open a pull request
unless the user explicitly asks"* default un-defused — so in two separate cold-start web sessions the
agent stalled at "branch pushed" and asked whether to open a PR at all. The `--portka-standard`
`CLAUDE.md` template (and this repo's own copy) now resolves both:
- **This committed file is the "explicit ask."** A new note states plainly that the standard's
  presence *is* the repo owner's standing instruction to open a PR — so open it **proactively** at
  step 3 for every change, never stop at "pushed" and ask.
- **The agent merges on green.** Merging happens through GitHub, not a local push to `main`, so a
  branch-pin doesn't block it; the branch-pinned modification is now **only** skipping the step-1
  `main` checkout. The self-contradicting "a human merges" is gone. An adversarial review of the new
  wording hardened three seams: the verb now matches ("forbids **pushing** directly to `main`" ↔ "not
  a local push"); a merge that GitHub legitimately **refuses** (branch protection, a required review
  the author can't give, token scope) falls back to handing back the green PR — *never* self-approve
  or admin/force-merge around it; and "green" now requires checks to have **registered and finished**
  (an empty/still-populating check list is not green). "Merging the PR is not releasing" is called out
  so it doesn't collide with the manual-tag/release rule.
- **A discoverable onboarding entry point.** The README now has an *"Onboard a new repo onto the
  Portka standard"* section pointing at `repo-bootstrap --portka-standard` as the one command that
  scaffolds the whole setup (#86 item 3).

### Fixed (app-website-evaluator → 1.7.0, #86 item 5) — project-Pages robots.txt is host-root-only
A GitHub **project** Pages site (`https://user.github.io/repo/`) serves `robots.txt`/`sitemap.xml`
from a subpath that crawlers never read — only the **host root** (`https://user.github.io/robots.txt`)
is honored. `evaluate-site.sh --url` now detects a subpath deploy, says so, and **probes the host
root** for `robots.txt`, warning when a subpath robots.txt would be silently ignored. Documented in
`reference.md`.

### Deferred to [IMPROVEMENTS.md](./IMPROVEMENTS.md)
- Offer a minimal language manifest (e.g. `pyproject.toml` for a detected Python repo) instead of a
  bare `VERSION` on greenfield bootstrap — it would unlock the native version-sync test path (#86 item 4).

### Tests
- New coverage: the standard's `CLAUDE.md` authorizes a proactive PR + agent-merge-on-green with no
  self-contradiction (the old "a human merges"/"stop at step 3" wording is asserted **gone**); and
  `--url` on a subpath deploy flags the caveat and probes the host-root robots.txt (via a fake `curl`).
  Suite: 212 passed, 0 failed, 1 skipped.

## [1.6.0] - 2026-07-08

Triage round: `repo-bootstrap` #81 + a mis-filed field report, and `video-bug-analyzer` #83.
`repo-bootstrap` → 1.6.0 and `video-bug-analyzer` → 1.6.0 (`app-website-evaluator` stays 1.4.0,
`tab-chord-formatter` stays 1.2.0). MINOR overall: new Portka-standard guidance + backward-compatible
scaffold correctness fixes and a heuristic refinement.

### Portka standard — funnel feedback, leave releases to humans, respect branch-pinned sessions
The workflow `CLAUDE.md` that `repo-bootstrap --portka-standard` installs (and this repo's own copy)
gained three standing rules, prompted by a field report that arrived as a *branch on this repo*
instead of an issue — the funnel this fixes:
- **Feedback goes to the marketplace's issue tracker, not stray branches.** A new "Reporting feedback
  on the tools you use" section tells an agent to file a **Plugin feedback** issue on
  `cportka/claude-plugins` (with a ready `gh issue create … --label feedback` command) and to treat
  a co-located marketplace repo as **read-only** — never open a branch/commit/PR on it. `gh issue` is
  added to the permissions allowlist so the command is pre-approved.
- **Releasing is the user's manual step.** Prepare the release in the PR (version + CHANGELOG), but
  never create/push a git tag or run `gh release` — hosted/sandbox environments block tag pushes, so
  it just fails. The user tags and cuts the release from the GitHub web UI after merge.
- **Branch-pinned sessions.** Step 1 now acknowledges hosted runs (e.g. Claude Code on the web) where
  the harness pins work to a feature branch and forbids `main`: skip the `main` checkout, open the PR
  from the assigned branch, and let a human merge — resolving the update-main-first vs. never-touch-main
  tension the field report hit.

### Fixed (repo-bootstrap → 1.6.0, #81 + field report)
- **Scaffolded CHANGELOG check is now anchored to a real release heading.** The generated
  `tests/run-tests.sh`, `version-sync.test.mjs`, and `test_version_sync.py` matched the version as a
  bare substring — so a URL, a prose mention, or an unrelated version satisfied it and a CHANGELOG
  with no `## [x.y.z]` section for the current version could ship green. All three now require a
  `## [version]` heading (dots escaped, brackets optional).
- **`npm test` is wired up for manifest repos.** A `package.json` with no `test` script (the common
  case the #59 native binding targets) now gets `"test": "node --test"` merged in (never clobbering an
  existing one), so the repo's own command runs the sync test — and the "run with" hint uses bare
  `node --test`, never the `node --test tests/` form that throws `ERR_MODULE_NOT_FOUND`.

### Fixed (video-bug-analyzer → 1.6.0, #83)
- **The `smoothness:` banner no longer cries "choppy" on a high-refresh capture.** A 120 Hz ProMotion
  recording of a 60 fps app reads as ~57 effective fps vs 120 nominal — which the heuristic reported
  as "~52% frames dropped/duplicated — likely choppy," a false positive (the duplicated frames are
  expected when the display refreshes faster than the app renders, not jank). When the nominal rate is
  a high display refresh (≥ 90 Hz) and the effective rate lands near a common animation cadence
  (~30/~60 fps), the banner now says e.g. *"~57 fps content on a 120 Hz capture — normal for a 60 fps
  app, not choppy; --motion/--pacing to check for real stutter."* Irregular shortfalls (effective not
  near a common cadence) are still flagged, and normal-refresh captures are unchanged.

### Deferred to [IMPROVEMENTS.md](./IMPROVEMENTS.md)
- Greenfield `--portka-standard` CI ships no language toolchain (no `setup-node`/`npm ci`), so a repo
  whose `tests/cases/*.sh` call a real toolchain is red on the runner though green locally (#81).
- A bare `VERSION` plus a later-added manifest can silently drift (the runner binds to the
  top-priority source only); an optional `--pages` deploy scaffold for greenfield front-ends; and an
  end-of-run "wrote N files" summary.

### Tests
- New coverage: the scaffolded CHANGELOG check rejects a loose-only version mention (bash + node:test);
  `scripts.test` is wired for a script-less `package.json`; the managed `CLAUDE.md` carries the
  feedback-funnel, manual-release, and branch-pinned guidance; `gh issue` is in the allowlist; and the
  `smoothness:` banner treats a 60 fps app on a 120 Hz capture as normal while still flagging a real
  shortfall (a fake `ffprobe` injects the rates). Suite: 210 passed, 0 failed, 1 skipped.

## [1.5.0] - 2026-07-06

Triage of the DedTxt dogfood feedback #79 — `app-website-evaluator`'s **first real `--dir` run on a
shipping static site** (DedTxt scored `A*` 100/100 over 82% of weight). `app-website-evaluator` →
1.4.0 (`video-bug-analyzer` stays 1.4.1; `repo-bootstrap` and `tab-chord-formatter` unchanged at
1.2.0). MINOR: a new pre-fetched input mode + a source-visible Security sub-score, both
backward-compatible.

### Added (app-website-evaluator → 1.4.0, #79)
- **`--html <file|-> [--headers <file|->]` — score already-fetched HTML without curl reaching the
  origin.** The primary `--url` mode needs `curl` to hit the origin, but web/remote Claude Code runs
  behind an egress proxy that 403s arbitrary hosts (DedTxt was blocked outright), so the whole live
  path was unavailable. Now an agent that fetched the page another way — an MCP tool, a headless
  browser, `web_fetch` — can pipe it in (`… | evaluate-site.sh --html -`) or pass a file, and pair
  `--headers` (e.g. `curl -sSI` output) to still score the live **HSTS / CSP / X-Content-Type-Options
  / Referrer-Policy** header checks. Exactly one of `--url` / `--dir` / `--html`; `--headers` requires
  `--html`; `--html -` and `--headers -` can't both read stdin.
- **Source-visible Security sub-score — Security is no longer a blanket `n/a` off the network (18% of
  weight).** A static host *can't* set HTTP headers, but it ships controls that are visible in the
  build: a `<meta http-equiv="Content-Security-Policy">`, a `/.well-known/security.txt`, and its
  third-party `<script>` posture. `--dir` / `--html` now score these — a `<meta>` CSP and a shipped
  `security.txt` are credited, and **zero third-party `<script>` origins** (all scripts same-origin /
  relative) is scored as the real minimal-supply-chain-surface win it is; third-party origins are
  listed with a "pin with SRI" nudge. Header CSP still wins when present (the `<meta>` check stands
  down to avoid double-counting). A truly control-free static page still reads `n/a` — honest.
- **`--dir` source-tree foot-gun guard.** Many sites generate `robots.txt` / `sitemap.xml` /
  `.well-known/security.txt` at build time, so pointing `--dir` at `src/` false-negatives Crawlability
  *and* Security. When `--dir` looks like a source tree (a `package.json` build script, or a `src/`
  with no root robots.txt/sitemap.xml), the tool now prints a NOTE to target the built/deployed output
  (`dist/`, `build/`, `out/`).
- The scorecard's partial-coverage footnote now says source-visible Security *is* scored and only the
  live signals (HTTPS / response headers, real perf numbers) need the origin — via `--url`,
  `--html --headers`, or Lighthouse.

### Docs
- `SKILL.md` and `reference.md` document the three input sources, call out the build-vs-source
  gotcha explicitly (generated robots/sitemap/security.txt), and explain the source-visible Security
  signals; README gains a `--html`/proxy example and the plugin-table copy is refreshed.

### Tests
- New coverage: `--html` scores a pre-fetched page (file and stdin) with no origin fetch; `--headers`
  drives the security-header checks in `--html` mode; the argument guards (`--headers` without
  `--html`, both-stdin) exit 2; a `<meta>`-CSP + `security.txt` + no-third-party-scripts build makes
  Security a scored dimension; third-party `<script>` origins are flagged while same-origin `src`s are
  ignored; and a source-tree `--dir` warns to point at the build. The existing dir-mode star / #63
  coverage tests still hold (a control-free page keeps Security `n/a`).

## [1.4.1] - 2026-07-05

Triage of round-6 dogfood feedback #70. `video-bug-analyzer` → 1.4.1 (others unchanged). PATCH: a
correctness refinement to `--cadence`, backward-compatible.

### Fixed (video-bug-analyzer → 1.4.1, #70)
- **`--cadence`/`--stutter` no longer lets a recording's pre-roll dominate "choppiest windows".** A
  clip that starts on a black screen / URL bar / static splash reads (after `mpdecimate`) as a run of
  `0 fps` windows, which previously topped the choppiest-windows ranking and competed with the
  freeze-gap section — pointing a reader at the pre-roll seconds instead of the real stutter. On an
  unscoped scan the tool now detects that leading static/near-black **lead-in**, excludes it from the
  ranking, and notes where content starts (a frozen splash in the lead-in still surfaces in the
  freeze gaps, which correctly caught it). The freeze-gap pass — which the reporter confirmed mapped
  1:1 onto the app's own `compile`/`prime` timing marks — is unchanged. Scoped scans
  (`--start`/`--end`) are unaffected; a continuous clip still gets the generic scoping hint (#64).
- The reporter's low-priority "machine-readable freeze-gap CSV" ask is recorded in
  [IMPROVEMENTS.md](./IMPROVEMENTS.md) (it needs an output-shape decision so a second table doesn't
  confuse consumers of the existing `t,unique_frames,fps` stdout).

Pre-merge adversarial review hardening: the lead-in is only treated as pre-roll when it is genuinely
near-static (idle windows **and** a busiest window far quieter than the content) — so active content
that merely **freezes early** (active → 0 fps → active) is not mistaken for pre-roll and its frozen
windows stay in the ranking, which is exactly what `--cadence` must headline.

### Tests
- New coverage: a 3s-black-pre-roll + 2s-content clip confirms the dead lead-in is excluded from the
  choppiest windows, the content-start note fires, and the freeze-gap pass still reports the frozen
  splash; an active-then-early-freeze clip confirms the frozen windows are **kept** in the ranking
  (not misread as pre-roll) — while the continuous-clip #64 scoping behavior is preserved.

## [1.4.0] - 2026-07-05

Triage of the round-6 dogfood feedback (#69). `video-bug-analyzer` → 1.4.0 (`app-website-evaluator`
stays 1.3.1; `repo-bootstrap` and `tab-chord-formatter` unchanged at 1.2.0). MINOR: two new
analysis modes, both backward-compatible, built on the existing motion-sampling / thresholding
plumbing.

### Added (video-bug-analyzer → 1.4.0, #69)
- **`--flow` — motion *character*, not just magnitude.** `--motion`/`--diff` can't tell "a disk
  spinning in place" from "a disk spiralling inward" — both light up the same. `--flow` computes a
  coarse block-matching optical flow between sampled frames and decomposes it about a center into
  its **rotational** (curl / "swirl") and **radial** (divergence / "suck") components, printing
  `t,speed,curl,div`. Reads: spinning in place = `|curl|` high, `div≈0`; sucking inward = `div<0`;
  spiralling inward ("suck + twirl") = high `curl` **and** `div<0`; panning = both ≈0. The headline
  classifies the dominant pattern. Center from `--flow-center fx:fy` (default frame center) or
  `--crop`; `--fps` sets the rate (raise it for fast motion). Pure Python (stdlib — no numpy/opencv);
  full-search matching with an interior-block restriction so the field stays unbiased, frames fit to
  160×160 (both axes) and the sampled-frame count is **capped** (with a note) so a long recording
  can't hang — scope with `--start`/`--end`. Textured subjects (a churning disk) are its sweet spot;
  outward *expansion* is under-measured (block matching assumes translation), so inward "suck" and
  rotation are the reliable reads.
- **`--occupancy` — subject extent.** Answers "how much of the frame does the subject actually
  fill?" — the "present but too small to see" case brightness/colour modes miss. Thresholds each
  sampled frame above the background and prints `t,coverage_pct,x,y,w,h` (coverage fraction +
  bounding box). "The galaxy is tiny" becomes `coverage ≈ 3%`, watchable as a camera pulls back.
  `--occupancy-threshold N` sets the cutoff, `--occupancy-dark` flips to a dark subject; the
  counterpart to `--blackdetect`'s empty-frame threshold. Honors `--crop`, `--start`/`--end`.
- The multi-clip batch idea (#69's third, lower-priority ask — run the same modes over N clips,
  one report keyed by clip) is recorded in [IMPROVEMENTS.md](./IMPROVEMENTS.md) rather than built
  this round (it overlaps `--compare-videos`).

### Tests
- New coverage: `--flow` classifies rotating noise as spin-in-place and a zoom-out as inward "suck"
  (block-matching validated against rotation/zoom/pan/static archetypes); `--occupancy` reads a low
  coverage % + the "too small" hint for a small subject and high for a big one; dry-run command +
  CSV-header pins for both; the `--flow` frame cap and the numeric `--occupancy-threshold` guard.
- Pre-merge adversarial review hardening: `--flow` fits frames to 160×160 and caps the sampled-frame
  count (an unbounded full-search could hang a long/portrait clip); a truncated PGM (killed ffmpeg)
  is skipped instead of raising `IndexError` (also in `--measure`/`--occupancy`); a non-integer
  `--occupancy-threshold` gives a clean error, and a decimal cutoff is tolerated; a bad
  `--flow-center` (out-of-range / non-finite) falls back to the frame center.

## [1.3.1] - 2026-07-03

Triage of the round-5 dogfood feedback (#66, #67). `app-website-evaluator` → 1.3.1 and
`video-bug-analyzer` → 1.3.1 (`repo-bootstrap` and `tab-chord-formatter` unchanged at 1.2.0).
PATCH: correctness + a smarter hint, all backward-compatible.

### Fixed (app-website-evaluator → 1.3.1, #67)
- **Multi-line (Prettier) tags are no longer read as missing.** Prettier splits a long tag across
  lines, but the tag-presence checks grepped line-by-line — so an attribute-per-line
  `<meta name="viewport" …>`, `<meta name="description" …>`, or `og:description` reported FAIL/WARN
  on a page that had them. Checks now match against a **whitespace-collapsed** copy of the HTML, so
  a multi-line tag matches identically to a single-line one. (Content extraction like the `<title>`
  length still reads the raw HTML.)
- **`type="module"` scripts are no longer flagged render-blocking.** Vite emits
  `<script type="module" src=…>`, which defers by spec — but the performance check warned "external
  `<script>` without async/defer". It now enumerates each `<script …>` tag and counts as
  render-blocking only an external `src` script that is **not** `async`/`defer` **and not**
  `type="module"`, so a page mixing a blocking classic script with deferred modules is judged on the
  classic one (and reports how many).

### Fixed (video-bug-analyzer → 1.3.1, #66)
- **`--motion` now honors `--crop`.** It previously measured whole-frame motion and silently ignored
  `--crop`, so the suggested "crop to the dust region" workaround was a no-op. Cropping now measures
  motion over just that ROI — lifting a subtle signal (drifting motes, a slow spinner) above the
  whole-frame downscale noise floor where it otherwise reads ~0 and is indistinguishable from frozen.

### Added (video-bug-analyzer → 1.3.1, #66)
- **Amplitude-floor hint.** When the peak inter-frame delta stays under ~3/255, the `--motion`
  headline says the amplitude is near the floor and — if not already cropped — points at
  `--crop W:H:X:Y` to isolate the region. Cropped and still near-zero, it reports the region as
  genuinely static rather than scale-quantized, making `--motion --crop` a clean A/B "did my fix add
  motion here?" instrument. Documented in `reference.md` and `--help`.

### Tests
- New coverage: multi-line/Prettier `<meta>` tags credited + `type="module"` treated as deferred
  while a classic `<script src>` still WARNs (#67); `--motion` honors `--crop` (dry-run chain +
  runtime), and the amplitude-floor hint fires unscoped and reports a cropped region as static (#66).

## [1.3.0] - 2026-07-02

Triage of the round-4 dogfood feedback (#62, #63, #64). `video-bug-analyzer` → 1.3.0 and
`app-website-evaluator` → 1.3.0 (`repo-bootstrap` and `tab-chord-formatter` unchanged at 1.2.0).
MINOR: new capabilities, all backward-compatible.

### Fixed (video-bug-analyzer → 1.3.0, #64)
- **Runs no longer overwrite each other.** The per-video default dir plus sequential names
  (`contact_0001.png` …) meant a second extraction over a different time window silently clobbered
  the first (the reporter lost their 0–6s overview to a 4.4–6.4s burst). If the output dir already
  holds PNGs, the new run is written into a **mode+window-tagged subdirectory** (e.g.
  `dense_1-2/`, counter-suffixed `dense_1-2_2/` when the same mode+window repeats) with a note —
  earlier frames stay untouched. Applies to explicit `--out` and the default dir alike; also under
  `--dry-run` (so printed commands match a real run), glob-safe for bracketed video names
  (`clip [1].mp4`), and skipped for analysis modes that write no PNGs.
- **`--cadence`/`--stutter` now flags an unscoped scan**: when run without `--start`/`--end`, the
  choppiest-windows summary notes that pre-roll (URL-bar typing, tab switching) can top the
  ranking and suggests re-running scoped — exactly the false-positive the reporter hit.

### Added (video-bug-analyzer → 1.3.0, #62)
- **`--stack` — ROI time-stack.** Crop a fixed band (`--crop`, required — a scrub bar, HUD, status
  row) and tile the samples **vertically** into `stack_0001.png`, so one image reads that region's
  evolution top-to-bottom across the clip. This is the "region-of-interest time-stack" view the
  scrub-bar dogfood assembled by hand and asked to have first-class. Honors `--start`/`--end`,
  `--fps`, `--label`; spills past 48 rows.
- **`--check-update`** compares the installed version against the marketplace's `main`
  (`plugin.json` fetched raw) and prints the `claude plugin update` command when trailing —
  closing #62's "installed rc.6, didn't know it was stale" gap. SemVer-aware (`sort -V`): a dev
  copy that is *ahead* of the marketplace is reported as such, not told to downgrade. Degrades
  gracefully offline (survives `set -euo pipefail` on a failed fetch); needs no `--video`. (#62's other friction — a freshly enabled plugin not surfacing mid-session —
  is the documented platform constraint: plugins load at session start; see IMPROVEMENTS.md.)

### Fixed (app-website-evaluator → 1.3.0, #63)
- **The overall grade is now coverage-honest.** Dir mode can't assess Security (18% of weight), but
  the headline read "overall 100/100 (A)" as if it had. A partial-coverage overall is now
  **starred** — `overall 100/100 (A*)` — with `* computed over N% of weight; unscored: …` and a
  dir-mode hint to run `--url` (or Lighthouse) for Security + live perf. `--json` gains
  `overall.coverage_weight_pct` + `overall.unscored`.

### Added (app-website-evaluator → 1.3.0, #63)
- **AI-readiness now parse-validates JSON-LD**: a block that fails to parse **FAILs** (invalid
  JSON-LD is silently ignored by assistants/search — worse than none), clean blocks pass, and
  **rich schema types** (FAQPage / HowTo / Review / AggregateRating / Product / Article / …) are
  credited as a strong AEO signal, with an info nudge when only basic types are present.

### Tests
- New coverage: collision guard preserves run 1 + redirects run 2; `--stack` e2e + dry-run + early
  `--crop` validation; `--check-update` online/offline; the cadence scoping hint (fires unscoped,
  silent scoped); the starred partial-coverage scorecard + `--json` coverage fields; JSON-LD
  parse-validation (broken → FAIL, FAQPage → credited).

## [1.2.0] - 2026-06-26

A feature wave — one high-impact addition per plugin, so all four bump to 1.2.0 (the marketplace
release): a printable PDF songbook (`tab-chord-formatter`), a standardized scorecard
(`app-website-evaluator`), a from-scratch frame-pacing mode (`video-bug-analyzer`), and native
version-sync tests (`repo-bootstrap`). MINOR, since each is a backward-compatible new capability.

### Added (tab-chord-formatter → 1.2.0)
- **Print mode → PDF songbook.** `format-tab.py` now has two modes: **screen** (the existing plain
  text) and **print**, which renders a clean, **single-font/size monospace PDF** (Courier New 10pt
  by default) via headless Chromium — `--print --pdf out.pdf`. Handles a **multi-song songbook**
  (split on `Artist – Title` lines or form-feeds), with **`--songs-per-page N`** (default 1 song per
  page), `--font`, `--size`, and `--dedent` (on by default — strips each song's common leading
  indentation so the margin is consistent and wide lines don't overflow). `--html` emits
  print-ready HTML for environments without Chromium.

### Added (app-website-evaluator → 1.2.0)
- **Standardized scorecard.** Every check is PASS (1.0) / WARN (0.5) / FAIL (0.0); each **dimension
  scores 0–100 with a letter grade** (A ≥90 … F <60), and the report ends with a **weight-averaged
  overall** grade — a repeatable answer to "how good is my site?". **`--json`** emits the same
  scorecard machine-readably (stdout; the human report → stderr). The SKILL/reference now define the
  rubric and a consistent report order (classification → scorecard → top fixes → by dimension →
  growth → strengths).

### Added (video-bug-analyzer → 1.2.0)
- **`--pacing` — a from-scratch timing mode.** Where `--cadence`/`--stutter` count unique *content*
  (mpdecimate), `--pacing` reads the actual per-frame **presentation timestamps** (ffprobe) and
  reports the interval between displayed frames — so **uneven timing / jank / VFR / a long-frame
  hitch is caught even when every frame's content differs**. Emits `t,interval_ms` and headlines the
  median/p95/max interval plus the worst hitches.

### Added (repo-bootstrap → 1.2.0)
- **Native version-sync test.** When `--portka-standard` detects a **`package.json`** or
  **`pyproject.toml`**, it now also emits the version↔CHANGELOG sync check **in the repo's own test
  runner** — `tests/version-sync.test.mjs` (`node --test`) or `tests/test_version_sync.py`
  (`pytest`/`unittest`) — so `npm test` / `pytest` enforces it, not only the standalone bash runner
  (the #59 reporter's recommendation). Cargo support and "fully replace the bash runner" stay on the
  roadmap.

### Tests
- New per-plugin coverage: tab-chord print/HTML/PDF + songs-per-page + dedent; the evaluator's
  scorecard (complete > bare) + `--json` validity; `--pacing` dry-run + e2e; and the native
  node:test / unittest version-sync emission (both run and pass). Suite: 126 passed.

## [1.1.2] - 2026-06-25

Bundles the feedback that arrived right after 1.1.1: makes `--portka-standard` safe on a mature
repo (#59) and surfaces FPS-stutter analysis in `video-bug-analyzer` (#56). `repo-bootstrap` →
1.1.2, `video-bug-analyzer` → 1.1.2 (`app-website-evaluator` 1.0.1, `tab-chord-formatter` 1.0.0
unchanged). Also closes #55 — its release-hygiene recommendations all shipped back in 1.0.3.

### Fixed (repo-bootstrap → 1.1.2, #59)
- **`--portka-standard` no longer regresses a mature repo.** It now **binds the version sync to the
  repo's existing source of truth** — `package.json` / `pyproject.toml` / `Cargo.toml` / a bare
  `VERSION` / a README `**Version:**` line — instead of always seeding `VERSION=0.1.0`. On a repo
  whose `package.json` is `0.22.x`, the old scaffold seeded a contradictory `VERSION` and shipped a
  **red** `run-tests.sh` (it grepped for a `## [0.1.0]` / `**Version:** 0.1.0` that didn't exist);
  the scaffolded runner now reads the native version and checks the README line **only when one
  exists**.
- **The scaffolded CI no longer collides with existing CI.** It is written as a specifically-named
  `portka-standard.yml` and is **skipped when the repo already has workflows** (with a note to wire
  the suite into your CI) unless `--force`.

### Added (repo-bootstrap → 1.1.2, #59)
- **`--print-only`** prints the `.claude/settings.json` (and, with `--portka-standard`, the
  `CLAUDE.md` workflow block) to stdout for you to **create by hand** — a human-authored write isn't
  subject to Claude Code's auto-mode permission classifier, which can refuse an *agent*-written
  `.claude/settings.json` in a web session (the exact denial #59 reported). The skill now documents
  asking for approval and falling back to `--print-only`.

### Added (video-bug-analyzer → 1.1.2, #56)
- **`--stutter` / `--fps-drops`** (aliases for `--cadence`) make the stutter / dropped-frame timeline
  discoverable by the name people reach for, and the mode now also reports the **longest freeze
  gaps** (sustained frozen spans, e.g. `@1.4s frozen for 633 ms`) via `freezedetect` — quantifying
  the "multi-hundred-ms gaps" of an FPS stall, alongside the existing effective-fps-per-window.
  (#56 was filed from `1.0.0-rc.6`, before `--cadence` shipped; this closes the discoverability +
  freeze-gap gap.)

### Closed
- **#55** (release-hygiene recommendations) — every item shipped in 1.0.3: `version-bump-guard` and
  the CHANGELOG-consistency check (P0), `--auto-update` + the README **Updating** section (P1),
  hardened `locate_marketplace()` and the PR template (P2).

### Repo
- Dogfood: this repo now carries a committed `.claude/CLAUDE.md` (the Portka workflow) written by
  `repo-bootstrap --portka-standard`. New tests cover native-version binding, the mature-repo
  no-clobber path, `--print-only`, CI-collision skipping, and the `--stutter` freeze-gap timeline.

## [1.1.1] - 2026-06-25

Extends `repo-bootstrap` to install the **Portka standard setup**, so a repo (and your machine)
starts already knowing how we work — no re-explaining the process each session. `repo-bootstrap`
→ 1.1.1 (other plugins unchanged: `video-bug-analyzer` 1.0.3, `app-website-evaluator` 1.0.1,
`tab-chord-formatter` 1.0.0). A plugin's version is the marketplace release in which it last
changed (see RELEASING).

### Added (repo-bootstrap → 1.1.1)
- **`--portka-standard`** installs the standard setup in one run:
  - a **workflow `CLAUDE.md`** (a managed block, idempotent) encoding the Portka process — update
    `main` first, branch for every change, tests + CI then a PR, merge on green, and hand back a
    short PR link the user deletes as confirmation;
  - a **permissions allowlist** for the git/`gh` commands that workflow needs, merged into
    `settings.json` without clobbering existing keys (so the back-and-forth isn't gated on
    re-approving the same tools);
  - a repo **`VERSION` / `CHANGELOG.md` / `README.md`** version triplet on **SemVer**
    (`MAJOR.MINOR.PATCH`), kept in sync by a **basic `tests/run-tests.sh`** that *enforces* valid
    SemVer + that the three agree (and runs any `tests/cases/*.sh`), plus **CI** on every push/PR.
- **`--scope user|project|both`** (default `both`) chooses where the workflow `CLAUDE.md` +
  permissions land: `~/.claude` (your machine), committed `./.claude` (web sessions + team), or
  both. The version/sync scaffold is always written to the repo, and existing
  `VERSION`/`CHANGELOG`/`README` are never clobbered (the test runner is overwritten only with
  `--force`).
- **`--home <path>`** overrides the home dir for user-scope writes (keeps the test suite off your
  real `~/.claude`).

### Added (tests)
- New `repo-bootstrap --portka-standard` coverage: project + user scaffolding, permissions merged
  into both settings while the marketplace/plugins survive, **the scaffolded suite passes on a
  fresh repo and fails once the version sync is broken** (proving enforcement), managed-block
  idempotency, and `--dry-run` writing nothing.

## [1.1.0] - 2026-06-25

A new plugin joins the marketplace, so this is a MINOR bump (`video-bug-analyzer`,
`repo-bootstrap`, `app-website-evaluator` are unchanged; a plugin's version is the marketplace
release in which it last changed — see RELEASING).

### Added (tab-chord-formatter → 1.0.0, new plugin)
- A new **`tab-formatting`** skill that turns a messy guitar tab or chord sheet — copied from a
  web page, a forum, or an email, with broken alignment, HTML entities, and inconsistent labels —
  into a clean, standard, readable layout: a metadata header (Title / Artist / Capo / Key /
  Tuning), `[Section]` labels, chords aligned over the right lyric syllables, and well-formed
  6-line ASCII tab blocks.
- The split that makes it reliable: a bundled **`format-tab.py`** does only the deterministic,
  idempotent cleanup (strip HTML tags + decode entities, CRLF→LF, tabs→spaces, trim trailing
  whitespace **without ever touching a line's internal alignment**, standardize section labels,
  collapse blank runs); the skill applies the judgment the script can't — re-aligning chords over
  lyrics, lifting inline `[G]` chords onto a chord line, inferring/numbering sections, and
  standardizing chord spelling. The canonical format spec lives in the skill's `reference.md`.
- Tests: a dedicated `format-tab.py` section — section normalization (`VERSE 1` → `[Verse 1]`,
  `[intro]`/`chorus:` → `[Intro]`/`[Chorus]`), HTML-entity decode, **internal-alignment
  preservation**, blank-line collapse, idempotency (format twice == once), and `--help` exits 0.

### Added (repo / feedback hygiene)
- **Feedback form is now current and self-enforcing.** The **Plugin feedback** issue form's
  plugin dropdown gained `app-website-evaluator` and `tab-chord-formatter` (it had fallen behind),
  and a new CI test asserts the dropdown options (minus the "other / not sure" escape) **exactly
  match the plugins in `marketplace.json`** — so adding a plugin without updating the form now
  fails CI instead of silently drifting. Parsed without a YAML dependency, consistent with the
  other form checks.

## [1.0.3] - 2026-06-24

Acting on the round-2 dogfood feedback (#46, #48, #49, #51, #52, #53) and a release-hygiene
review. `video-bug-analyzer` → 1.0.3, `repo-bootstrap` → 1.0.3 (`app-website-evaluator` unchanged
at 1.0.1). A plugin's version is the marketplace release in which it last changed (see RELEASING).

### Fixed (video-bug-analyzer → 1.0.3)
- **`--label` now burns ABSOLUTE source time**, not burst-relative — timestamp bursts add the
  burst start (and `--start`-seeked dense/scene/diff/contact add `--start`) to the drawtext pts, so
  a label reads `00:01:18` instead of `00:00:01.5`. Raised in #51/#52/#53.
- **Feedback link no longer reports `version=unknown`** when the script runs standalone (fetched
  raw, no repo tree): an embedded `VBA_VERSION` is the fallback, kept in lockstep with `plugin.json`
  by a test. (#51/#52/#53)
- **A narrow `--timestamps` window now warns** ("--window 0.1s @ 2fps spans <1 frame … raise
  --window or --fps") instead of silently extracting 0 frames. (#53)

### Added (repo-bootstrap → 1.0.3)
- **`--auto-update`** sets `"autoUpdate": true` on the marketplace entry (verified shape against the
  settings schema), merging without clobbering existing keys. Documented with the #61854 caveat
  that, for third-party marketplaces, it currently refreshes the catalog but may not re-install
  plugin code — `claude plugin update` remains the reliable path.
- **Hardened `locate_marketplace()`**: walks upward (bounded) to find `marketplace.json` instead of
  a brittle fixed `../../../../../`, so resolution works from the installed-plugin cache layout too.

### Added (repo / release hygiene)
- **CI `version-bump-guard`**: a plugin whose files change must bump its `plugin.json` version, so
  fixes can't ship invisibly (P0-1).
- **CHANGELOG consistency check**: every `plugin.json` version must have a `## [x.y.z]` heading, so
  tag-driven release notes are never empty (P0-2).
- A **PR template** with a release checklist; an **Updating** section in the README (per-plugin
  `claude plugin update`, the auto-update toggle + #61854 caveat, kill switches); and a documented
  **versioning model** in RELEASING.md.

### Docs (web-session / discoverability, #51/#52)
- README documents the explicit `Skill(skill="video-bug-analyzer:video-bug-analysis")` invocation
  and a **standalone / not-installed** path (fetch `extract-frames.sh` raw and run it) — the
  enabled-but-not-loaded behavior on Claude Code web is a platform limitation, not something the
  plugin can fix from inside a session.

## [1.0.2] - 2026-06-22

Release tooling and submission prep — no plugin code changed (`video-bug-analyzer` 1.0.0,
`repo-bootstrap` 1.0.0, `app-website-evaluator` 1.0.1 are unchanged).

### Added
- **Auto-release workflow** (`.github/workflows/release.yml`): pushing a `vX.Y.Z` tag now creates
  a GitHub Release whose notes are extracted from the matching `## [x.y.z]` CHANGELOG section
  (falling back to GitHub's auto-generated notes). Applies to tags cut after this lands (v1.0.2+);
  v1.0.0/v1.0.1 are released manually.
- **buildwithclaude submission kit** (`submissions/buildwithclaude/`): `prepare.sh` stages the
  `video-bug-analysis` skill into a buildwithclaude fork (pointing back to `cportka/claude-plugins`
  via `plugin.json`), with a README of the fork/PR steps.
- Tests now lint scripts under `submissions/` and assert the release workflow is wired to tags +
  CHANGELOG, and that the current version has a CHANGELOG section. RELEASING.md updated.

## [1.0.1] - 2026-06-22

Dogfooding our own `app-website-evaluator` on the project's own GitHub Pages site, then fixing
what it flagged — brand + web assets the 1.0.0 site was missing.

### Added (repo / Pages site)
- **Brand assets:** an SVG **logo** (`assets/logo.svg`) + **favicon** (`favicon.svg`), an
  `apple-touch-icon` and a 1200×630 **`og:image`** (`assets/og.png`, rendered with ffmpeg) so
  shared links preview richly.
- **Social/SEO meta** in `index.html`: `og:image`/`twitter:card` (absolute URLs), `og:url`,
  `canonical`, `theme-color`, and the logo in the page header.
- **Crawlability / AI-readiness:** `robots.txt` (+ sitemap reference), `sitemap.xml`, and an
  **`llms.txt`** that maps the marketplace and its three plugins for LLMs.

### Changed
- **app-website-evaluator → 1.0.1:** the checker now also flags a missing `<meta name="theme-color">`
  (a gap the dogfood surfaced on our own site). `reference.md` brand checklist updated.

## [1.0.0] - 2026-06-22

First stable release of the **portka-tools** marketplace, after 19 release candidates of
dogfooding `video-bug-analyzer` on real bugs. All three plugins are now **1.0.0**.

### video-bug-analyzer 1.0.0
- Graduates from rc.19 with no behavioral change from rc.19 except the bonus below. The full
  feature set: contact-sheet / scene-cut / per-timestamp extraction; `--strip`, `--diff`,
  `--label`, `--crop`, `--intro`; and analysis modes `--blackdetect`, `--ocr-roi`, `--measure`,
  `--probe`, `--palette`, `--ab`, `--compare-videos`, `--cadence`, `--motion`, plus the automatic
  `smoothness:` header. (Per-RC history is the rc.1–rc.19 entries below.)
- **Added `--saturation`** — a colour-saturation timeline (`signalstats` SATAVG per frame), so
  "clownish/over-saturated vs muted/elegant" is measurable and verifiable after a fix (the
  recurring rc.16/rc.17/rc.19 dogfood ask).

### repo-bootstrap 1.0.0
- Graduates from rc.1. **Added `--dry-run`** (preview the merged `.claude/settings.json` and
  planned CI write without touching disk), complementing the existing idempotent merge, `--list`,
  `--ci`/`--force`, marketplace validation, and the one-paste `/plugin` CLI fallback.

### app-website-evaluator 1.0.0 (new plugin)
- A new **`app-evaluation`** skill: classify the target (type + audience + goal), gather evidence
  with the bundled **`evaluate-site.sh`** (`--url` live or `--dir` local; checks crawlability,
  SEO, social/sharing, brand assets, AI-readiness incl. `llms.txt`, security headers, and
  performance hints), then deliver a **prioritized, evidence-backed** report tailored to the
  site's type and community — including which communities to join/submit to and concrete PR wins.
  Self-referential: it judges each property (and its own advice) against what's best for *that*
  kind of app/website and *that* community. Full checklists, the by-type submission directory,
  and the impact×effort rubric live in the skill's `reference.md`.

### Repo
- **GitHub Pages** landing page (since rc.14) at `cportka.github.io/claude-plugins`.
- **Cleanup:** stripped the per-change `# ADDED:/# CHANGED:` provenance prefixes from the scripts
  (keeping the explanatory text); the shipped-history that lived in `IMPROVEMENTS.md` is now
  consolidated here, leaving IMPROVEMENTS as a forward-looking roadmap.
- Test suite: **102 checks**, including the new plugin's e2e, `--saturation`, and bootstrap
  `--dry-run`; the `--help` documentation check is derived from the argparse (no hand-kept list).

## [1.0.0-rc.19] - 2026-06-22

From the "splash doesn't play on mobile" dogfood (#43, iOS Safari vs MacBook Firefox). Its top
asks — compare mode, smoothness header, contact `--label` — already shipped in rc.17/rc.18; the
new one is a first-seconds preset, since load/splash bugs always live at t=0.
`video-bug-analyzer` → 1.0.0-rc.19.

### Added
- **`--intro`** (issue #43) — load/splash preset: the first ~2s as a dense, labelled contact
  sheet (= `--start 0 --end 2 --fps 12 --contact --label`, portrait-aware). Every part yields to
  an explicit flag (`--end 3` / `--fps 8` still win). "The intro does X" is the most common load
  report and people kept re-typing those flags.

### Docs
- An **"an animation didn't play"** note (SKILL + reference, issue #43): frames confirm the
  *absence* of an animation but not the *cause* (DOM-present-but-paused, deferred first paint, JS
  threw, reduced-motion) — pair the video pass with a DOM/console capture and a code read. Builds
  on the existing headless-virtual-time/`getAnimations()` capture note.

### Notes
- #43 re-raised compare mode (`--compare-videos`, rc.18), the smoothness header (rc.18), contact
  `--label` (rc.18), and motion magnitude (`--motion`, rc.17) — all already shipped; `--intro`
  was the remaining gap.

## [1.0.0-rc.18] - 2026-06-22

From the fresh-vs-replay dogfood (#41): comparing two clips of the same intro meant running the
tool twice and eyeballing two sheets with different time axes, and the "is it choppy" smoking gun
(avg_frame_rate 24 vs nominal 60) lived in raw ffprobe, outside the tool.
`video-bug-analyzer` → 1.0.0-rc.18.

### Added
- **`--compare-videos a,b`** (issue #41, "a top-3 real request") — one stacked contact sheet, a
  **row per clip**, each sampled into `--cols` tiles across its **own** duration (a normalized
  phase axis) so different-length clips line up by % through the sequence, not absolute time.
  The visual companion to `--ab`'s divergence number. Writes `<out>/compare.png`; `--label` burns
  each tile's timestamp; needs `ffprobe`.
- **Automatic `smoothness:` header on every run** — effective (`avg_frame_rate`) vs nominal
  (`r_frame_rate`) fps plus a dropped/duplicated-frame estimate. The single best free "is it
  choppy?" number; no more reaching for raw ffprobe.

### Changed
- **`--label` now applies to contact tiles** (and `--compare-videos`) — drawtext is burned
  per-frame before tiling, which is exactly what timing analysis wants. The old "not applied to
  contact" note is gone.

### Notes
- #41's event-alignment ask (`--align-on scene` / per-clip `--t0`, so two clips line up on an
  event when it lands at a different phase fraction) is logged in IMPROVEMENTS as the next step
  for compare. #41's motion-magnitude reaffirmation shipped in rc.17 (`--motion`).

## [1.0.0-rc.17] - 2026-06-22

A 1.0.0 shore-up: incorporates the latest dogfood (#39) and tightens tests + token usage ahead
of the final release. `video-bug-analyzer` → 1.0.0-rc.17.

### Added
- **`--motion`** (issue #39) — motion timeline: prints `t,motion` (mean inter-frame pixel delta,
  0–255) per sampled frame, so "is it moving / where does motion concentrate / does it feel too
  long?" becomes a number. The quantitative companion to `--diff` (built on
  `tblend=difference` + `signalstats`); headlines the average and peak moment. Needs `python3`.

### Changed
- **SKILL.md slimmed ~29%** (1468→1047 words): the per-mode prose (which duplicated
  `reference.md`) is now a compact "pick by the question" table plus the key *frames-can't-see-
  state* steer. All detail still lives in `reference.md` + `--help`. Lower context cost every
  session, same discoverability.
- **Tests: the `--help` documentation check is now derived from the argparse** (every `--flag`
  case arm must appear in `--help`) instead of a hand-maintained list — auto-covers new flags and
  removes an upkeep footgun. Added `--motion` e2e + dry-run.

### Docs
- reference.md: a capture-side note that **headless virtual time doesn't drive the compositor**,
  so CSS animations won't advance unless you freeze `getAnimations().currentTime` or use real
  wall-clock — explains a "nothing moving" clip (#39).

### Notes
- #39's optical-flow/trajectory overlay (coherent-vs-random motion) and per-shot saturation/hue
  histogram remain logged in IMPROVEMENTS; `--motion` covers the magnitude/"where" half.

## [1.0.0-rc.16] - 2026-06-22

From the stutter-localization dogfood (#37, OSP v0.16.3 WebGPU splash): the avg-vs-nominal
frame-rate split caught the choppiness, but the reporter wanted to see *when* it stutters, not
just an average. `video-bug-analyzer` → 1.0.0-rc.16.

### Added
- **`--cadence`** (issue #37) — frame-cadence / jitter timeline. Reports the container's nominal
  rate (`r_frame_rate`) vs its real average (`avg_frame_rate`) — a big gap = dropped/duplicated
  frames (the dogfood MVP that localized the perf bug to overdraw) — then runs `mpdecimate` to
  count *unique* frames per `--window` bin (default 0.5s), printing a `t,unique_frames,fps` CSV
  and headlining the choppiest windows so a hitch localizes to a span (e.g. an end-of-splash
  burst). Measures unique-content cadence (a static scene reads low — the honest signal). Honors
  `--start`/`--end`; uses ffmpeg `mpdecimate` + `ffprobe`, needs `python3`. Documented in
  `--help`, SKILL.md, reference.md; covered by e2e + dry-run + help-doc tests.

### Notes
- #37's other asks logged in IMPROVEMENTS: a per-shot **saturation histogram** (HSV, to make
  "clownish vs elegant" measurable — tractable via `signalstats`, likely next), an **overdraw/
  fill-rate** hint (not derivable from pixels — needs DPR/CSS size), and **motion-coherence**
  (optical flow). The avg/nominal split surfaced here pairs with rc.13's `--probe`.

## [1.0.0-rc.15] - 2026-06-21

From the cross-browser dogfood (#35): two captures of the same intro (Safari iOS vs Firefox/
macOS) used to find a splash bug that only appears on one browser. Side-by-side tiles made the
divergence visible; the ask was to flag *where* in time two clips differ.
`video-bug-analyzer` → 1.0.0-rc.15.

### Added
- **`--ab <other>`** (issue #35) — A/B divergence: compares `--video` against another capture of
  the same sequence and prints a `t,ssim` CSV (1.0 = identical, lower = more different),
  headlining the most divergent moments — i.e. "these intros differ most at 0.20–0.28 s" in one
  step. Both clips are sampled at `--fps` and scaled to the primary's size; `--start`/`--end`
  align the window on both. Built on ffmpeg's `ssim` filter. The headline cross-browser-bug tool.

### Notes
- #35's other asks are logged in IMPROVEMENTS as the next priorities: a cadence/stutter timeline
  (dropped/duplicated frames + frame-time variance — the reporter hand-ran `mpdecimate`), and a
  per-blob motion/trajectory readout. Different aspect ratios are stretched to compare; a
  letterboxed compare is a possible follow-up.

## [1.0.0-rc.14] - 2026-06-21

A GitHub Pages landing page for the marketplace, plus a colour-palette mode from the
art-direction dogfood (#33, where the workflow was used to reverse-engineer a reference clip's
choreography and palette). `video-bug-analyzer` → 1.0.0-rc.14.

### Added
- **GitHub Pages site** — a self-contained `index.html` (with `.nojekyll`) at the repo root,
  served from `main`: what Portka Tools is, the two plugins, how to add and use them, and a
  feedback link. Linked from the README header. This also chips at the discoverability gap
  (issue #21) by giving the project a real web page.
- **`--palette`** (issue #33) prints a clip's dominant colours as a hex swatch list
  (`#rrggbb  rgb(...)`), `--colors <n>` for how many (default 8). Narrow with `--start`/`--end`
  to read one phase's palette — for an art-direction *reference*, the colours are the
  deliverable. Built on ffmpeg `palettegen`; `python3` reads the swatch PPM. Documented in
  `--help`, SKILL.md, reference.md; covered by e2e + dry-run + help-doc tests.

### Notes
- #33's phase *boundaries* are already served by `--list-scenes` (+ a timestamped contact tile
  for the phase timeline); SKILL.md now frames the reference-reading workflow. Deferred to
  IMPROVEMENTS: automatic phase *labeling* (semantic) and a motion/trajectory readout.
- No plugin behaviour changed beyond the new `--palette` mode.

## [1.0.0-rc.13] - 2026-06-21

From the v0.15.x **mobile (portrait) intro** dogfood (#31): tuning a load splash on a 1170×2532
capture, where the splash is authored in `vmin` — which is viewport *width* in portrait but
*height* in landscape — so a feature's "fraction of the viewport" depends on orientation. The
ask was capture-context + orientation-aware measurements. `video-bug-analyzer` → 1.0.0-rc.13.

### Added
- **`--probe`** prints the capture's geometry — dimensions, aspect ratio (reduced + decimal),
  **orientation** (portrait/landscape/square), fps, duration — and which axis CSS `vmin` maps to,
  with a note that devicePixelRatio can't be read from pixels alone. Run it before measuring so
  percentages are read on the right axis. Uses `ffprobe`.

### Changed
- **`--measure`** now reports **both** axes: the CSV is
  `t,w_px,h_px,diam_px,diam_pct_w,diam_pct_h,cx,cy` (was a single `diam_pct` = % of width). The
  run summary names the capture's orientation and which column is the `vmin` axis, so
  responsive-UI tuning doesn't reason about the wrong dimension.

### Notes
- #31's circle-diameter-over-time ask was already shipped as `--measure` in rc.12 (the reporter's
  recordings predate it); this round makes it orientation-aware. Still deferred to IMPROVEMENTS:
  a two-timestamp centered overlay/diff, and a numeric-plot rendering over the CSVs.

## [1.0.0-rc.12] - 2026-06-20

From the v0.15.0 intro dogfood (#29): aligning a load-splash's forming event horizon with the
real render's shadow — a *measurement* task ("how big is the splash core vs the real shadow, as
a fraction of the viewport"). Timing and the obvious size jump were easy; the gap was geometry —
a naive center-row dark-run gave garbage because the photon ring and accretion disk break the
dark run. `video-bug-analyzer` → 1.0.0-rc.12.

### Added
- **`--measure W:H:X:Y`** — geometry/measurement: inside the ROI, bounds a feature once per
  sampled frame (ffmpeg extracts grayscale frames, **python3** thresholds each and computes a
  true 2-D bounding box — robust where a center-row scan fails) and prints
  `t,w_px,h_px,diam_px,diam_pct,cx,cy`: bounding-box size, the major-axis **diameter** in px and
  **% of viewport width**, and the **center** in full-frame px. **`--measure-bright`** measures a
  bright feature (a ring/glow) instead of the default dark one; **`--measure-limit <n>`** is the
  luma threshold (default 80). `--fps` sets the rate; honors `--start`/`--end`; `ffprobe`
  supplies the % column. Reporting as % of viewport also answers
  #29's dpr/units ask — the `diam_pct` column is dpr-independent (retina px don't mislead).
  Documented in `--help`, SKILL.md, reference.md; covered by e2e + dry-run + help-doc tests.
- SKILL guidance for "how big / where" (visual-tuning) vs "what's wrong" (bug-spotting), and to
  report sizes as % of viewport.

### Notes
- Deferred to IMPROVEMENTS: a two-timestamp overlay/diff at matched scale (#29's request #2;
  `--strip` is the current side-by-side), and a numeric-plot rendering over the measure/OCR CSVs.

## [1.0.0-rc.11] - 2026-06-20

From the OneStillPoint v0.14.5 dogfood (#27): chasing "adding a body sometimes drops the
count" — a **state/logic bug whose only symptom was a panel number changing** (4→5→4), with
the offending bodies leaving *off-screen*. Frame analysis alone couldn't root-cause it; the
tester had to write a headless sim harness. The repeatedly-requested ROI value tracker (asked
in #23, #25, and #27 — "the single biggest gap") closes most of that gap.
`video-bug-analyzer` → 1.0.0-rc.11.

### Added
- **`--ocr-roi W:H:X:Y`** — value tracker: OCRs a small region (a panel readout — body counts,
  a Speed value, a timer) once per sampled frame and prints a `t,text` CSV to stdout, so a
  number changing over time is localised in seconds where staring at frames can't help.
  **`--ocr-digits`** restricts recognition to digits + a few separators (cleaner for numeric
  readouts); `--fps` sets the sample rate; honors `--start`/`--end`. Requires `tesseract` (the
  one mode beyond ffmpeg) — prints an apt/brew install hint and exits if it's missing. CI now
  installs `tesseract-ocr` so the e2e runs. Documented in `--help`, SKILL.md, reference.md.
- **State-vs-render diagnostic steer** (SKILL.md + reference.md + an on-run note): if a tracked
  value changes with no correlated pixel change, the cause is off-screen logic/state — say so
  and point at logs / a small headless repro instead of extracting more frames.

### Notes
- Deferred to IMPROVEMENTS: an app-state/console-log hook at flagged timestamps (#27), cursor/
  click tracking, and contact-sheet timestamp burn-in + a `frame,t` CSV index.

## [1.0.0-rc.10] - 2026-06-20

From a black-screen RCA dogfood on OneStillPoint v0.14.4 (#25), where the analysis nailed the
bug but the tester had to hand-crop the canvas and write a custom luminance trace because
`blackdetect` was fooled by a persistent UI panel. `video-bug-analyzer` → 1.0.0-rc.10.

### Added
- **`--blackdetect`** finds blacked-out spans and classifies each as **PERMANENT** (sustained
  to EOF — a stuck/crashed renderer) or **transient** (a flash), printing
  `black START -> END (dur) — …`. Permanence uses `ffprobe` for the source duration; spans
  still list without it. Honors `--crop` (so a static UI overlay — the dogfood's lil-gui panel
  — can be excluded before the black-ratio test, the exact manual step the reporter did by
  hand) and `--start`/`--end`. Tunables: **`--black-min <sec>`** (min span, default 0.1) and
  **`--black-ratio <r>`** (`pic_th`, default 0.98; lower if an overlay keeps pixels lit).
  Documented in `--help`, SKILL.md, reference.md; covered by e2e + dry-run + help-doc tests.

### Notes
- Pairs with rc.9's `--crop`: the reporter's two manual steps (crop the render canvas, then
  test for black) are now `--blackdetect --crop …`.
- Deferred to IMPROVEMENTS as future ideas: panel/HUD OCR at the failure frame, cursor/click
  tracking, and timestamp burn-in on the contact sheet + a `frame,t` CSV index.

## [1.0.0-rc.9] - 2026-06-20

From an FPS-stamped perf-recording dogfood on the Claude.ai web app (#23), where the tester
hand-cropped the on-screen HUD and zoomed it to read FPS/res per second — "the fastest path
to the diagnosis." `video-bug-analyzer` → 1.0.0-rc.9.

### Added
- **`--crop W:H:X:Y`** crops a region (ffmpeg geometry) *before* scaling, so a small UI area —
  an on-screen FPS/HUD readout, a counter, a tiny status label — is zoomed to fill the frame
  and becomes legible while tokens stay low. Works in every mode (dense/scene/contact/diff/
  timestamps); `iw`/`ih` expressions are allowed (e.g. `--crop iw/4:ih/4:0:0`). Documented in
  `--help`, SKILL.md, and reference.md, with crop e2e + dry-run + help-doc tests.

### Notes
- Already shipped in earlier RCs (the tester was on rc.7): the end-of-run pre-filled feedback
  link (rc.7), the `repo-bootstrap` `/plugin …` one-paste CLI fallback (rc.7), and scene-cut
  detection via `--list-scenes`/`--scene` (rc.6).
- Deferred to IMPROVEMENTS as future ideas: OCR of an on-screen HUD into an FPS-over-time CSV,
  and an automatic stutter/cadence metric. The session-start hot-load gap is a Claude Code
  architecture limit (mitigated by `--dry-run` + "enable one session ahead").

## [1.0.0-rc.8] - 2026-06-20

From a `git clone` dogfood on the Claude.ai web app (#21). `video-bug-analyzer` → 1.0.0-rc.8.

### Fixed
- **Flaky help-doc tests:** `tests/run-tests.sh` piped `--help` into `grep -q` under
  `set -o pipefail`; `grep -q` closes the pipe on first match, the producer dies with SIGPIPE
  (PIPESTATUS 141), and pipefail then fails the pipeline — so documented flags intermittently
  reported as missing. All `… | grep -q` checks now capture output and match a here-string.

### Added / Changed
- `--list-scenes` now prints a clear hint ("no scene cuts at threshold N; try a lower
  `--scene`") when a clip has no cuts, instead of silent output.
- `--version` is now documented in `--help`; enriched `plugin.json` keywords.
- Feedback issue form gained a **"Claude.ai web app (not Claude Code)"** environment option
  (and "Claude API / SDK") — the #21 session wasn't Claude Code.

### Notes
- The README plugin table is already at the current version (the structured version-sync test
  enforces it); the reporter's `0.3.0` sighting was a stale clone. Discoverability (no registry
  entry / repo topics) is logged in IMPROVEMENTS — it's resolved by the community submission +
  GitHub repo description/topics (manual).

## [1.0.0-rc.7] - 2026-06-20

From the 2nd black-hole-visualizer dogfood (#19). `video-bug-analyzer` → 1.0.0-rc.7.

### Added
- **End-of-run feedback nudge:** `extract-frames.sh` now prints a one-click, pre-filled
  GitHub issue link (plugin + ffmpeg version + the exact command, URL-encoded) on stderr after
  a real run, with a one-line reminder to click it. Suppress with `VBA_NO_FEEDBACK_HINT=1`.
- **`--version`** prints the plugin version (easy to cite in feedback).
- `repo-bootstrap` now also prints a **`/plugin marketplace add` + `/plugin install` one-paste
  CLI fallback** and documents that the committed-settings path may be blocked by Claude
  Code's auto-permission classifier until approved (#19).

### Docs
- "Plugins load at session start — enable one session ahead; use `--dry-run` to get the
  commands if a request arrives early" (SKILL + INTEGRATE). Hot-load is a Claude Code limit,
  noted in IMPROVEMENTS. `plugin.json` remains the single source of truth for version.

## [1.0.0-rc.6] - 2026-06-20

Implements the three backlog ideas from the black-hole-visualizer feedback (#16) as new
options. `video-bug-analyzer` → 1.0.0-rc.6.

### Added
- **`--list-scenes`**: prints the timestamps (seconds) of detected scene cuts and exits —
  auto-pick interesting moments to feed into `--timestamps`. Threshold via `--scene` (def 0.3).
- **`--diff`**: frame-difference mode (`tblend`) — each frame is the change from the previous
  one (bright = motion), to confirm what moved and infer direction.
- **`--label`**: burns the source timestamp (`drawtext`) onto each frame in
  dense/`--diff`/`--timestamps` modes. Best-effort — a runtime drawtext+font *probe* means it
  silently no-ops (never breaks a run) when the ffmpeg build lacks drawtext or a font.
- Tests for all three (e2e + always-on dry-run/help checks).

## [1.0.0-rc.5] - 2026-06-20

From the black-hole-visualizer dogfood (#16). `video-bug-analyzer` → 1.0.0-rc.5.

### Added
- **`--dry-run`**: prints the exact ffmpeg command(s) the script would run, without running
  them (no ffmpeg required, nothing written). Lets a live agent that can't load the plugin
  mid-session replicate the workflow by hand — the standout ask from #16.

### Fixed
- `set_vfr_flag` no longer shells out to a missing ffmpeg (it assumes the modern `-fps_mode`
  when ffmpeg is absent), so `--dry-run` works on a host without ffmpeg.

### Notes
- A high-fps burst around a flagged moment is already `--timestamps <t> --fps 12 --window`.
  Scene-cut timestamp auto-pick, frame-diff/optical-flow overlays, and timestamp burn-in are
  logged in IMPROVEMENTS.

## [1.0.0-rc.4] - 2026-06-19

From the NFT Toolkit dogfood (#14) — used to *read on-screen text* from a portrait phone
capture (not a bug). `video-bug-analyzer` → 1.0.0-rc.4.

### Changed
- **Broader skill trigger:** the `video-bug-analysis` description now covers non-bug "read the
  screen" tasks (inventory a site's UI, transcribe a demo) in addition to bug diagnosis, so it
  surfaces for those; SKILL body steers dense-text reads to full-res individual frames.
- **Portrait contact sheets:** auto-drop to `--cols 2` for portrait sources (ffprobe-detected,
  or `--portrait`), with a note that full-res individual frames read best for dense small text.

### Added
- **Legibility guard:** contact mode warns (via ffprobe) when tiles downscale the source >2.5×,
  suggesting individual frames / fewer cols / larger `--tile-width`.
- `--portrait` flag; tests for portrait auto-cols and the legibility warning.

## [1.0.0-rc.3] - 2026-06-19

From the second DedTxt dogfood (#12; rc.2 succeeded and the feedback auto-submitted via the
prefilled one-click link). `video-bug-analyzer` → 1.0.0-rc.3.

### Changed
- **Per-video default output dir:** frames now default to `.frames/<video-name>/` so a second
  clip in the same session doesn't clobber the first. `--out` overrides; `--strip` stays
  `.frames`.
- **`--strip` handles mismatched resolutions:** both frames are scaled to a common height
  before `hstack`, so a `.mov` frame and a `.webm` frame stitch cleanly.

### Added
- **Sparse-capture warning:** when `ffprobe` is available and the source's real frame rate is
  well below the requested `--fps`, the script notes that extra fps just repeats frames.
- Tests for no-clobber output, mismatched-resolution `--strip`, and the sparse warning.
- IMPROVEMENTS: logged auto-`--text` (text-heavy detection) as a deferred idea.

## [1.0.0-rc.2] - 2026-06-05

From the DedTxt dogfood (rc.1 found + fixed a real layout bug end-to-end on the web; ffmpeg
was already on PATH). `video-bug-analyzer` → 1.0.0-rc.2.

### Changed
- Contact-sheet default `--tile-width` 320 → **480** (320 was illegible for text/code UIs).
- Softened the ffmpeg note in SKILL/usage: ffmpeg is preinstalled in many environments;
  install is only attempted if it's missing.

### Added
- **`--text`** contact preset (640px tiles for code/transcript UIs, unless `--tile-width` set).
- **`--strip a.png,b.png`** (alias `--compare`): hstack two existing frames into `strip.png`
  — a before/after with no re-extraction; needs no `--video`.
- **`report-feedback.sh`**: auto-collects plugin/ffmpeg/OS diagnostics and emits a copy-paste
  report **plus a prefilled one-click GitHub issue link** (no auth/scope/session-network
  needed). Documents why silent auto-submit is impossible (network allowlist + MCP repo-scope
  + permission classifier) and the file-directly-if-possible fallback.
- Tests for `--strip`, `--text`, and the feedback assembler.

## [1.0.0-rc.1] - 2026-06-05

First release candidate. Both plugins (`video-bug-analyzer`, `repo-bootstrap`) are at
`1.0.0-rc.1`; the final `1.0.0` follows after debugging + dogfooding (see the manual gate).

### Fixed
- **Token bomb in dense/scene extraction** (`extract-frames.sh`): dense (`--fps`) and scene
  (`--scene`) frames are now width-capped via a new `--max-width` (default 1280, never
  upscales) — previously they emitted native resolution, so a 4K recording dumped multi-MB
  PNGs into context. Contact/timestamp modes already scaled. `reference.md` corrected to
  describe the actual per-mode scaling.
- **Self-defeating SessionStart hook** (`ensure-ffmpeg.sh`): removed the slow static
  download from the hook — under its 120s timeout it was killed mid-download, so it neither
  installed ffmpeg nor reached its warning. The hook now does fast installs only (apt/brew +
  cached binary) and immediately emits its `additionalContext` fallback; the uncapped static
  download stays in `extract-frames.sh` on first use. Test section 12 updated to match.
- **Broken CHANGELOG release links**: cutting `v1.0.0-rc.1` as a real annotated tag/release so
  the `[1.0.0-rc.1]` link resolves (historical links may still 404 until back-tagged).
- **Description drift**: the `marketplace.json` entry now matches the canonical `plugin.json`
  description verbatim (the 0.5.1 "aligned" claim is now actually true).

### Added
- `repo-bootstrap`: `--list` to print known plugin names, and a non-fatal warning when a
  `--plugin` name isn't found in a locatable `marketplace.json`.
- Tightened the README version-sync test to a structured plugin-table parse (was a loose
  substring grep); added tests for the bootstrap warning/`--list`.

### Changed
- All versions → `1.0.0-rc.1`; README header + plugin table + CHANGELOG consistent.

## [0.5.1] - 2026-06-05

Submission-prep for the Anthropic community marketplace — docs/metadata only, no behavior
change.

### Changed
- `video-bug-analyzer` 0.3.1: `plugin.json` description now matches the submission copy
  (overview contact sheet / scene-cut / per-timestamp zoom with before/after strips,
  ffmpeg auto-install); `homepage` points at the plugin directory.
- Tightened the `video-bug-analysis` skill frontmatter description to be more
  trigger-precise (explicit `.mov`/`.mp4` + approximate-timestamp cues).
- Aligned the marketplace entry description with the above.
- Validated with `claude plugin validate --strict` (plugin + marketplace): passes clean.

## [0.5.0] - 2026-06-05

Driven by a first-user report: the method works well; getting ffmpeg installed is the whole
ballgame in sandboxes.

### Added
- `video-bug-analyzer` 0.3.0 **`--timestamps`** mode: for each moment, extract a dense burst
  over a `--window` plus a **before/after strip** (`hstack` of the first & last frame) — the
  by-hand "show the transient" workflow, now built in. New `--window` and `--frame-width`
  (default 820px, keeps text legible) flags.

### Changed
- Installer now tries a **GitHub static build** (BtbN/FFmpeg-Builds, pinned `n7.1`) before
  johnvansickle, since GitHub release assets are reachable in many sandboxes where apt and
  other hosts are blocked. Override with `$VBA_FFMPEG_URL`. Applies to `extract-frames.sh`
  and the SessionStart hook.
- Skill + docs make the **still-screenshot fallback first-class** (not a last resort) and
  make **"commit `.claude/settings.json`, then start a NEW session"** the loud first step.
- `docs/INTEGRATE.md` documents the permission reality: a downloaded binary can't be silently
  self-installed — the user must approve it (with the exact `permissions.allow` rule shown).

## [0.4.1] - 2026-06-05

### Fixed
- `video-bug-analyzer` 0.2.3: when `apt`/`brew` are unavailable or blocked, `extract-frames.sh`
  and the SessionStart hook now fall back to downloading a **static ffmpeg build** (arch-
  detected) into a shared cache and adding it to PATH — addresses sessions where ffmpeg
  simply isn't installed and the package manager can't run. If that also fails (fully
  offline), the give-up message points to a still screenshot. A `find | head` pipe in the
  installer was replaced with `-print -quit` to avoid a `pipefail`/SIGPIPE edge under
  `set -e`.

## [0.4.0] - 2026-06-05

### Fixed
- `video-bug-analyzer` 0.2.2: `extract-frames.sh` now uses `-fps_mode vfr` on modern ffmpeg
  (≥5.1) instead of the deprecated `-vsync vfr`, falling back to `-vsync` on older builds —
  fixes deprecation warnings and scene/contact-mode misbehavior on recent ffmpeg. Also
  prints the ffmpeg version at startup to aid troubleshooting.

### Added
- `docs/INTEGRATE.md`: portable drop-in guide for adopting the marketplace in another repo
  or session (enable steps, verification, ffmpeg troubleshooting).
- GitHub issue form `.github/ISSUE_TEMPLATE/plugin-feedback.yml` (+ `config.yml`) to collect
  structured feedback that drives new versions.
- Tests: validate any `.github/ISSUE_TEMPLATE/*.yml` is non-empty with `name:`/`description:`.

## [0.3.1] - 2026-06-03

Polish only — no behavior changes.

### Changed
- Trimmed the `video-bug-analysis` and `repo-bootstrap` skill docs (and `reference.md`) for
  lower token use while keeping every caveat and instruction exact.
- Rewrote the README far more concisely (kept all essential guidance).
- Bumped `video-bug-analyzer` to 0.2.1 and `repo-bootstrap` to 0.1.1 (doc-only).

### Added
- `IMPROVEMENTS.md`: pros / cons / weaknesses and improvement ideas per plugin and for the
  tests, kept out of the skills to keep in-context instructions lean.
- Tests: marketplace↔plugin consistency (no orphans, name matches dir + entry), semver check
  on each `plugin.json`, and a README version-sync check.

## [0.3.0] - 2026-06-03

### Added
- New **`repo-bootstrap`** plugin (v0.1.0): a `repo-bootstrap` skill plus
  `bootstrap-repo.sh`, which writes/merges a repo's `.claude/settings.json` to enable
  `portka-tools` plugins (so they load in ephemeral Claude Code web sessions) and can add a
  `validate` CI workflow. JSON merges are non-clobbering and idempotent.
- Always-on end-to-end tests for `repo-bootstrap` (settings scaffolding, `--ci` workflow,
  merge-safety) — these run even without ffmpeg.

### Changed
- README: explicit "Adding a plugin to a repo or session" instructions covering local CLI,
  a specific repo / web session (via `repo-bootstrap` or by hand), and one-off session use;
  added the `repo-bootstrap` plugin and usage sections; bumped to repo v0.3.0.

## [0.2.0] - 2026-06-03

### Added
- `video-bug-analyzer` **contact-sheet mode** (`--contact`, with `--cols`/`--rows`/
  `--tile-width`): tiles sampled frames into a single image so a whole span can be read in
  one file with far fewer tokens, then re-extracted densely on the symptom region.
- `video-bug-analyzer` **SessionStart hook** (`hooks/hooks.json` + `hooks/ensure-ffmpeg.sh`)
  that best-effort pre-installs ffmpeg at session start; idempotent and non-blocking, and
  reports via `additionalContext` when a restricted network prevents installation.
- Test coverage for the new hook (JSON + script lint) and contact-sheet extraction.

### Changed
- Bumped `video-bug-analyzer` to 0.2.0; updated SKILL.md, reference.md, and README to
  document contact-sheet mode and the ffmpeg hook.

## [0.1.0] - 2026-06-03

### Added
- Initial `portka-tools` marketplace (`.claude-plugin/marketplace.json`).
- `video-bug-analyzer` plugin (v0.1.0) with the `video-bug-analysis` skill: workflow,
  `reference.md` reliability matrix, and the `extract-frames.sh` extraction script.
- MIT `LICENSE` (© 2026 Chris Portka).
- Fleshed-out `README.md` with install, usage, plugin table, and test instructions.
- Self-contained test runner `tests/run-tests.sh` covering manifest validation, skill
  frontmatter, script syntax/CLI behavior, shellcheck, and end-to-end ffmpeg extraction.
- `validate` GitHub Actions workflow that runs the test runner with `ffmpeg` and
  `shellcheck` installed.

[1.17.1]: https://github.com/cportka/claude-plugins/releases/tag/v1.17.1
[1.17.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.17.0
[1.16.1]: https://github.com/cportka/claude-plugins/releases/tag/v1.16.1
[1.16.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.16.0
[1.15.1]: https://github.com/cportka/claude-plugins/releases/tag/v1.15.1
[1.15.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.15.0
[1.14.1]: https://github.com/cportka/claude-plugins/releases/tag/v1.14.1
[1.14.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.14.0
[1.13.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.13.0
[1.12.1]: https://github.com/cportka/claude-plugins/releases/tag/v1.12.1
[1.12.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.12.0
[1.11.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.11.0
[1.10.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.10.0
[1.9.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.9.0
[1.8.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.8.0
[1.7.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.7.0
[1.6.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.6.0
[1.5.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.5.0
[1.4.1]: https://github.com/cportka/claude-plugins/releases/tag/v1.4.1
[1.4.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.4.0
[1.3.1]: https://github.com/cportka/claude-plugins/releases/tag/v1.3.1
[1.3.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.3.0
[1.2.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.2.0
[1.1.2]: https://github.com/cportka/claude-plugins/releases/tag/v1.1.2
[1.1.1]: https://github.com/cportka/claude-plugins/releases/tag/v1.1.1
[1.1.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.1.0
[1.0.3]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.3
[1.0.2]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.2
[1.0.1]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.1
[1.0.0]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0
[1.0.0-rc.19]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.19
[1.0.0-rc.18]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.18
[1.0.0-rc.17]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.17
[1.0.0-rc.16]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.16
[1.0.0-rc.15]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.15
[1.0.0-rc.14]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.14
[1.0.0-rc.13]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.13
[1.0.0-rc.12]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.12
[1.0.0-rc.11]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.11
[1.0.0-rc.10]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.10
[1.0.0-rc.9]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.9
[1.0.0-rc.8]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.8
[1.0.0-rc.7]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.7
[1.0.0-rc.6]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.6
[1.0.0-rc.5]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.5
[1.0.0-rc.4]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.4
[1.0.0-rc.3]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.3
[1.0.0-rc.2]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.2
[1.0.0-rc.1]: https://github.com/cportka/claude-plugins/releases/tag/v1.0.0-rc.1
[0.5.1]: https://github.com/cportka/claude-plugins/releases/tag/v0.5.1
[0.5.0]: https://github.com/cportka/claude-plugins/releases/tag/v0.5.0
[0.4.1]: https://github.com/cportka/claude-plugins/releases/tag/v0.4.1
[0.4.0]: https://github.com/cportka/claude-plugins/releases/tag/v0.4.0
[0.3.1]: https://github.com/cportka/claude-plugins/releases/tag/v0.3.1
[0.3.0]: https://github.com/cportka/claude-plugins/releases/tag/v0.3.0
[0.2.0]: https://github.com/cportka/claude-plugins/releases/tag/v0.2.0
[0.1.0]: https://github.com/cportka/claude-plugins/releases/tag/v0.1.0
