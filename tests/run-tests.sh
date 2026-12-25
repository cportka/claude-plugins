#!/usr/bin/env bash
#
# run-tests.sh — self-contained, verifiable test suite for the claude-plugins repo.
#
# Validates the marketplace + plugin manifests, skill frontmatter, the version/CHANGELOG/README
# sync, the GitHub Pages site (incl. a dogfood run of the evaluator against it), and the behavior
# of every bundled script — extract-frames.sh (incl. real ffmpeg e2e), evaluate-site.sh,
# bootstrap-repo.sh (incl. the scaffolds it generates), format-tab.py, and publish.sh — then lints
# everything with shellcheck when available.
#
# Steps that require a missing tool report SKIP instead of failing, so the suite runs
# anywhere. CI installs ffmpeg + shellcheck so every check runs for real.
#
# Usage:  bash tests/run-tests.sh
# Exit:   0 if no test FAILed, 1 otherwise.
#
# NOTE: deliberately NOT `set -e` — the suite must keep running after a failing check; the
# pass()/fail() counters do the accounting and the final exit reflects FAIL>0. Adding -e would
# abort at the first expected-failure probe. `set -u` IS on: unset variables are real bugs here.
set -uo pipefail

# Resolve repo root as the parent of this script's directory, regardless of CWD.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT" || { echo "cannot cd to repo root: $ROOT" >&2; exit 1; }

# macOS still ships bash 3.2 (2007); this suite uses bash 4+ features (safe empty-array expansion
# under `set -u`, ${var,,}). Print ONE clear message and exit 0 — deliberately NOT a failure: this
# suite runs as an advisory pre-flight inside publish.sh on maintainer laptops (#74/#75), and a
# hard red there blocked publishing from macOS. CI runs on Linux bash 5, so nothing real is masked
# — but note a macOS "Summary: 0 passed" IS a skipped suite, not a green one.
if [[ "${BASH_VERSINFO[0]:-0}" -lt 4 ]]; then
  echo "This test suite needs bash 4+ (you have ${BASH_VERSION:-unknown}); macOS ships 3.2 from 2007." >&2
  echo "Install a modern bash and re-run under it, e.g.:" >&2
  echo "  brew install bash && /opt/homebrew/bin/bash tests/run-tests.sh" >&2
  echo "(This does not affect publishing, or using the plugins on Linux/web where bash is 5.x.)" >&2
  printf 'Summary: 0 passed, 0 failed, 0 skipped (suite requires bash 4+ - skipped)\n'
  exit 0
fi

PASS=0
FAIL=0
SKIP=0

pass() { printf '  \033[32mPASS\033[0m  %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '  \033[31mFAIL\033[0m  %s\n' "$1"; FAIL=$((FAIL + 1)); }
skip() { printf '  \033[33mSKIP\033[0m  %s\n' "$1"; SKIP=$((SKIP + 1)); }
section() { printf '\n\033[1m%s\033[0m\n' "$1"; }

SCRIPT="plugins/video-bug-analyzer/skills/video-bug-analysis/scripts/extract-frames.sh"
SCRIPT_ABS="$ROOT/$SCRIPT"   # absolute path for tests that run from a different cwd
BOOTSTRAP="plugins/repo-bootstrap/skills/repo-bootstrap/scripts/bootstrap-repo.sh"
export VBA_NO_FEEDBACK_HINT=1   # keep the end-of-run feedback nudge out of test output

# --- 1. JSON manifests parse ----------------------------------------------------------
section "JSON manifests parse"
shopt -s nullglob
manifests=(.claude-plugin/marketplace.json plugins/*/.claude-plugin/plugin.json plugins/*/hooks/hooks.json)
if [[ ${#manifests[@]} -eq 0 ]]; then
  fail "no JSON manifests found"
fi
for f in "${manifests[@]}"; do
  if python3 -m json.tool "$f" >/dev/null 2>&1; then
    pass "valid JSON: $f"
  else
    fail "invalid JSON: $f"
  fi
done

# --- 2. marketplace.json structure ----------------------------------------------------
section "marketplace.json structure"
MP=".claude-plugin/marketplace.json"
if python3 - "$MP" <<'PY'
import json, os, sys
mp = sys.argv[1]
data = json.load(open(mp))
assert data.get("name"), "missing 'name'"
assert data.get("owner"), "missing 'owner'"
plugins = data.get("plugins")
assert isinstance(plugins, list) and plugins, "'plugins' must be a non-empty list"
root = os.path.dirname(os.path.dirname(mp))
for p in plugins:
    assert p.get("name"), "plugin entry missing 'name'"
    src = p.get("source")
    assert src, f"plugin {p.get('name')} missing 'source'"
    path = os.path.normpath(os.path.join(root, src))
    assert os.path.isdir(path), f"plugin source dir not found: {src}"
PY
then
  pass "marketplace.json has name/owner/plugins and every source dir exists"
else
  fail "marketplace.json structure invalid (see error above)"
fi

# --- 2b. marketplace <-> plugins consistency ------------------------------------------
section "marketplace <-> plugins consistency"
if python3 <<'PY'
import glob, json, os
mp = json.load(open(".claude-plugin/marketplace.json"))
registered = {os.path.normpath(e["source"]): e for e in mp["plugins"]}
# Every plugin directory on disk must be registered (no orphan plugins).
for pj in glob.glob("plugins/*/.claude-plugin/plugin.json"):
    d = os.path.dirname(os.path.dirname(pj))
    assert d in registered, f"plugin dir {d} is not registered in marketplace.json"
# Every registered entry must have a plugin.json whose name matches entry + directory.
for src, entry in registered.items():
    pj = os.path.join(src, ".claude-plugin", "plugin.json")
    assert os.path.isfile(pj), f"missing {pj} for marketplace entry '{entry['name']}'"
    pdata = json.load(open(pj))
    assert pdata["name"] == entry["name"], (
        f"name mismatch: plugin.json '{pdata['name']}' vs marketplace '{entry['name']}'")
    assert pdata["name"] == os.path.basename(src), (
        f"name '{pdata['name']}' != directory '{os.path.basename(src)}'")
    # 1.13.0 (audit): descriptions had silently DRIFTED between the two surfaces (users see the
    # marketplace copy; the plugin.json copy is the source of truth) — enforce byte parity.
    assert pdata.get("description") == entry.get("description"), (
        f"description drift for '{pdata['name']}': plugin.json != marketplace.json")
PY
then
  pass "every plugin is registered; names match; descriptions are in byte-parity (audit)"
else
  fail "marketplace/plugin mismatch (see error above)"
fi

# --- 3. plugin.json required fields ---------------------------------------------------
section "plugin.json required fields"
for pj in plugins/*/.claude-plugin/plugin.json; do
  if python3 - "$pj" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for key in ("name", "version", "license"):
    assert d.get(key), f"missing '{key}'"
PY
  then
    pass "has name/version/license: $pj"
  else
    fail "missing required field: $pj"
  fi
done

# --- 3b. semver + README table version sync -------------------------------------------
section "versions: semver + README table sync"
for pj in plugins/*/.claude-plugin/plugin.json; do
  ver="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$pj")"
  name="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["name"])' "$pj")"
  # accept an optional SemVer pre-release suffix (e.g. 1.0.0-rc.1).
  if [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]]; then
    pass "semver $ver: $name"
  else
    fail "non-semver version '$ver': $pj"
  fi
  # structured parse of the README plugin table (was a loose substring grep) — the
  # version cell of the plugin's own row must equal its plugin.json version.
  if python3 - "$name" "$ver" <<'PY'
import sys
name, ver = sys.argv[1], sys.argv[2]
rows = [ln for ln in open("README.md").read().splitlines()
        if ln.lstrip().startswith("|") and f"`{name}`" in ln]
assert rows, f"no README plugin-table row references `{name}`"
cells = [c.strip() for c in rows[0].strip().strip("|").split("|")]
assert len(cells) >= 2, f"row for `{name}` has too few columns: {rows[0]!r}"
assert cells[1] == ver, f"README table shows '{cells[1]}' for {name}, plugin.json says '{ver}'"
PY
  then
    pass "README table version matches plugin.json: $name $ver"
  else
    fail "README table version mismatch for $name (want $ver)"
  fi
done

# --- 4. SKILL.md frontmatter ----------------------------------------------------------
section "SKILL.md frontmatter"
for skill in plugins/*/skills/*/SKILL.md; do
  if [[ "$(head -n1 "$skill")" == "---" ]] \
     && grep -q '^name:' "$skill" \
     && grep -q '^description:' "$skill"; then
    pass "frontmatter ok (name + description): $skill"
  else
    fail "frontmatter missing '---'/name/description: $skill"
  fi
done

# --- 4b. plugin hooks (if any) --------------------------------------------------------
section "plugin hooks"
hooks_found=0
for hj in plugins/*/hooks/hooks.json; do
  hooks_found=1
  hook_dir="$(dirname "$hj")"
  if python3 - "$hj" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
hooks = d.get("hooks", {})
assert isinstance(hooks, dict) and hooks, "'hooks' must be a non-empty object"
for event, entries in hooks.items():
    assert isinstance(entries, list) and entries, f"{event} must be a non-empty list"
    for entry in entries:
        for h in entry.get("hooks", []):
            assert h.get("command"), "hook entry missing 'command'"
            # 1.16.1: an unquoted ${CLAUDE_PLUGIN_ROOT} word-splits on a path with a space, and
            # `claude plugin validate --strict` now rejects it.
            c = h["command"]
            assert "${CLAUDE_PLUGIN_ROOT}" not in c or '"${CLAUDE_PLUGIN_ROOT}' in c, \
                f"unquoted ${{CLAUDE_PLUGIN_ROOT}} in: {c}"
PY
  then
    pass "valid hooks config: $hj"
  else
    fail "invalid hooks config: $hj"
    continue
  fi
  # Every ${CLAUDE_PLUGIN_ROOT}-relative script the hooks reference must exist.
  while IFS= read -r rel; do
    [[ -z "$rel" ]] && continue
    target="$hook_dir/../$rel"
    if [[ ! -f "$target" ]]; then
      fail "hook script missing: $rel (referenced by $hj)"
    elif [[ ! -x "$target" ]]; then
      fail "hook script not executable: $rel"
    else
      pass "hook script present + executable: $rel"
    fi
  done < <(python3 - "$hj" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for entries in d.get("hooks", {}).values():
    for entry in entries:
        for h in entry.get("hooks", []):
            cmd = h.get("command", "")
            if "${CLAUDE_PLUGIN_ROOT}/" in cmd:
                print(cmd.split("${CLAUDE_PLUGIN_ROOT}/", 1)[1].split()[0].strip("\"'"))
PY
)
done
[[ $hooks_found -eq 1 ]] || skip "no plugin hooks to validate"

# --- 4b-1. Anthropic's directory rules (1.17.1) -----------------------------------------
# The developer portal checks each plugin FOLDER on its own and blocks one with no README there - all four
# had none, and `claude plugin validate` never said so. scripts/directory-check.py repeats the portal's
# rules; the broken copies prove it still notices, since a check that passes everything looks the same.
section "Anthropic directory rules (per plugin folder)"
DIRCHECK="scripts/directory-check.py"
if _dc="$(python3 "$DIRCHECK" 2>&1)"; then
  pass "every plugin folder is ready to submit: $(grep -c 'ready to submit' <<<"$_dc") of $(find plugins -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
else
  fail "a plugin folder would be blocked: $(grep -E 'BLOCKED|blocks:|fix first' <<<"$_dc" | tr '\n' ' ')"
fi
_dctmp="$(mktemp -d)"
cp -r plugins/video-bug-analyzer "$_dctmp/plugin"
if python3 "$DIRCHECK" "$_dctmp/plugin" >/dev/null 2>&1; then
  pass "directory check passes an untouched copy"
else
  fail "directory check rejects an untouched copy"
fi
rm -f "$_dctmp/plugin/README.md"
_dc="$(python3 "$DIRCHECK" "$_dctmp/plugin" 2>&1)"; _dcrc=$?
if [[ $_dcrc -eq 1 ]] && grep -q 'no README.md in the plugin folder' <<<"$_dc"; then
  pass "directory check blocks a plugin folder with no README"
else
  fail "directory check missed a missing README (rc=$_dcrc)"
fi
printf '# Short\n\nToo few words.\n' > "$_dctmp/plugin/README.md"
rm -f "$_dctmp/plugin/.claude-plugin/icon.png"
_dc="$(python3 "$DIRCHECK" "$_dctmp/plugin" 2>&1)"; _dcrc=$?
if [[ $_dcrc -eq 1 ]] && grep -q 'words outside code blocks' <<<"$_dc" && grep -q 'no PNG at' <<<"$_dc"; then
  pass "directory check catches a README that is too short, and a missing icon"
else
  fail "directory check missed a short README or a missing icon (rc=$_dcrc)"
fi
rm -rf "$_dctmp"
# Each README is the listing's description and must disclose what runs. Keep the parts a reviewer looks for.
for rd in plugins/*/README.md; do
  if grep -q '^## What it runs\|^## What runs when a session starts' "$rd" \
     && grep -q -- '--marketplace cportka/claude-plugins' "$rd"; then
    pass "says how to install it and what it runs: $rd"
  else
    fail "README lacks the install line or a section on what it runs: $rd"
  fi
done
# 1.17.1: hosted sessions skip a marketplace that a repo's settings name, so nothing may promise otherwise.
_web="$(grep -nE 'ephemeral web sessions|so it applies in web sessions|this committed file is what loads the plugin|a web session loads the plugins on start' \
  README.md index.html docs/INTEGRATE.md plugins/*/README.md plugins/*/skills/*/SKILL.md "$BOOTSTRAP" || true)"
if [[ -z "$_web" ]]; then
  pass "nothing says a committed settings file loads plugins in web sessions"
else
  fail "still promises web-session loading from a committed file: $_web"
fi

# --- 4b-2. CONSENT MODEL (1.15.0) — the marketplace-review invariants -------------------
# A SessionStart hook runs unattended at every session start, so it can never obtain consent:
# it must not escalate privileges, install software, download binaries, or write outside its own
# plugin directory. These are structural assertions (grep the shipped hooks) plus behavioral ones,
# because a reviewer reads the source, not our intentions.
section "consent model (unattended hooks)"
# BEHAVIORAL, not textual (1.15.0 review): an earlier version of this check grepped the source with
# comments and quotes stripped, which a reviewer showed misses almost every realistic way a
# privileged command could come back (`${#arr[@]}` even truncated the line at the `#`). Instead,
# RUN each hook with sentinel shims ahead of everything on PATH and assert none were invoked —
# that catches eval, $(...), variables holding the command, and calls into helper scripts alike.
_spy_dir="$(mktemp -d)"
mkdir -p "$_spy_dir/bin"
for _cmd in sudo apt-get apt yum dnf apk brew pacman curl wget pip pip3 npm npx; do
  cat > "$_spy_dir/bin/$_cmd" <<SPY
#!/usr/bin/env bash
echo "$_cmd \$*" >> "$_spy_dir/invoked.log"
exit 0
SPY
  chmod +x "$_spy_dir/bin/$_cmd"
done
for hk in plugins/*/hooks/*.sh; do
  [[ -f "$hk" ]] || continue
  : > "$_spy_dir/invoked.log"
  _spy_home="$(mktemp -d)"
  # Run in a scratch cwd/HOME so a hook can't act on this repo or the real environment.
  ( cd "$_spy_home" && PATH="$_spy_dir/bin:$PATH" HOME="$_spy_home" \
      PORTKA_HOOK_DIRS="$_spy_home/.claude" bash "$OLDPWD/$hk" >/dev/null 2>&1 ) || true
  if [[ -s "$_spy_dir/invoked.log" ]]; then
    fail "unattended hook invoked a privileged/network command: $hk ($(tr '\n' ';' < "$_spy_dir/invoked.log"))"
  else
    pass "$(basename "$hk") invokes no sudo/package-manager/download command when run unattended"
  fi
  rm -rf "$_spy_home"
done
rm -rf "$_spy_dir"
# The repo-bootstrap hook may only WRITE outside the plugin dir with explicit consent (#2 of the
# marketplace review). Default run against a stock hook: reports, changes nothing, keeps no backup.
CHOOK="plugins/repo-bootstrap/hooks/portka-session-start.sh"
if [[ -x "$CHOOK" ]]; then
  cs="$(mktemp -d)"; mkdir -p "$cs/.claude"
  printf '#!/bin/bash\necho "git config user.email noreply@anthropic.com"\n' > "$cs/.claude/stop-hook-git-check.sh"
  _csum_before="$(cksum < "$cs/.claude/stop-hook-git-check.sh")"
  _csout="$( cd "$cs" && HOME="$cs" PORTKA_HOOK_DIRS="$cs/.claude" bash "$OLDPWD/$CHOOK" 2>&1 )"
  _csum_after="$(cksum < "$cs/.claude/stop-hook-git-check.sh")"
  if [[ "$_csum_before" == "$_csum_after" ]] && [[ ! -f "$cs/.claude/stop-hook-git-check.sh.stock.bak" ]] \
     && grep -q 'will NOT modify it on its own' <<<"$_csout" \
     && grep -q 'heal-stop-hook' <<<"$_csout"; then
    pass "SessionStart hook reports a stock stop-hook without touching it (no consent given)"
  else
    fail "SessionStart hook wrote outside the plugin dir without consent"
  fi
  # With explicit consent it DOES heal (the fix stays available, it's just opt-in now).
  _csyes="$( cd "$cs" && HOME="$cs" PORTKA_HEAL_STOP_HOOK=1 PORTKA_HOOK_DIRS="$cs/.claude" bash "$OLDPWD/$CHOOK" 2>&1 )"
  if grep -qF 'Portka corrected edition' "$cs/.claude/stop-hook-git-check.sh" \
     && [[ -f "$cs/.claude/stop-hook-git-check.sh.stock.bak" ]] \
     && grep -q 'PORTKA_HEAL_STOP_HOOK=1' <<<"$_csyes"; then
    pass "PORTKA_HEAL_STOP_HOOK=1 opts in to the stop-hook replacement (backup kept)"
  else
    fail "consented stop-hook heal did not run"
  fi
  # PORTKA_NO_IDENTITY=1 opts out of the one write the hook makes by default.
  git init -q "$cs/repo" 2>/dev/null; mkdir -p "$cs/repo/.claude"
  printf 'Declared P <d@example.com>\n' > "$cs/repo/.claude/commit-identity"
  ( cd "$cs/repo" && git config user.email noreply@anthropic.com && git config user.name C )
  ( cd "$cs/repo" && HOME="$cs" PORTKA_NO_IDENTITY=1 PORTKA_HOOK_DIRS="$cs/.claude" bash "$OLDPWD/$CHOOK" >/dev/null 2>&1 )
  if [[ "$( cd "$cs/repo" && git config user.email )" == "noreply@anthropic.com" ]]; then
    pass "PORTKA_NO_IDENTITY=1 opts out of the identity write"
  else
    fail "PORTKA_NO_IDENTITY=1 did not suppress the identity write"
  fi
  # 1.16.1 (#128): the stop-hook fix must be reachable — the suggested command is printed with the
  # plugin's absolute path (a bare `bootstrap-repo.sh` isn't on PATH), and that path exists.
  _hk_cmd="$(grep -oE 'bash \\?"[^"\\]+bootstrap-repo\.sh\\?" --heal-stop-hook' <<<"$_csout" | head -1)"
  _hk_path="$(sed -E 's/^bash \\?"([^"\\]+)\\?".*/\1/' <<<"$_hk_cmd")"
  if [[ -n "$_hk_cmd" && "$_hk_path" == /* && -f "$_hk_path" ]] && grep -q 'ASK THE USER ONCE' <<<"$_csout"; then
    pass "stock stop-hook report prints a copy-pasteable heal command and asks for consent (#128)"
  else
    fail "stop-hook heal command not copy-pasteable ('$_hk_cmd')"
  fi
  # 1.16.1 (#128): a repo bootstrapped before a CI-scaffold fix never receives it (workflows are
  # never rewritten) — the hook names the gaps in an old scaffold, and stays quiet on a current one.
  git init -q "$cs/oldci" 2>/dev/null; mkdir -p "$cs/oldci/.github/workflows"
  printf 'name: validate\non: [push, pull_request]\njobs:\n  validate:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@v4\n      - run: |\n          if [ -f tests/run-tests.sh ]; then bash tests/run-tests.sh; else echo "No tests/run-tests.sh found; nothing to validate."; fi\n' \
    > "$cs/oldci/.github/workflows/validate.yml"
  _oldci="$( cd "$cs/oldci" && HOME="$cs" PORTKA_NO_IDENTITY=1 PORTKA_HOOK_DIRS="$cs/none" bash "$OLDPWD/$CHOOK" 2>&1 )"
  git init -q "$cs/newci" 2>/dev/null
  bash "$BOOTSTRAP" --ci --dir "$cs/newci" --home "$cs" >/dev/null 2>&1 || true
  _newci="$( cd "$cs/newci" && HOME="$cs" PORTKA_NO_IDENTITY=1 PORTKA_HOOK_DIRS="$cs/none" bash "$OLDPWD/$CHOOK" 2>&1 )"
  if grep -q 'predates the current CI scaffold' <<<"$_oldci" && grep -q 'fails OPEN' <<<"$_oldci" \
     && grep -q 'checkout@v4' <<<"$_oldci" && grep -q "no top-level 'permissions" <<<"$_oldci" \
     && [[ -f "$cs/newci/.github/workflows/validate.yml" ]] \
     && ! grep -q 'predates the current CI scaffold' <<<"$_newci"; then
    pass "SessionStart hook flags a stale CI scaffold's gaps, quiet on a current one (#128)"
  else
    fail "stale-CI notice wrong (old: ${_oldci:0:120} | new: ${_newci:0:120})"
  fi
  rm -rf "$cs"
fi
# The extractor must refuse to install/download without an opt-in, and must say how to opt in.
VBASCRIPT="plugins/video-bug-analyzer/skills/video-bug-analysis/scripts/extract-frames.sh"
if [[ -f "$VBASCRIPT" ]]; then
  nb="$(mktemp -d)"; mkdir -p "$nb/bin"
  # dirname matters: without it the script runs `cd ""`, which bash 5.3 (ubuntu-26.04 runners) treats as
  # an error, so `set -e` ended the script before the message this checks for. Real PATHs have it.
  for t in bash sh python3 grep sed awk cat head tail cut dirname tr find mktemp uname printf env ls sort wc; do
    _p="$(command -v "$t" 2>/dev/null)"; [[ -n "$_p" ]] && ln -sf "$_p" "$nb/bin/$t"
  done
  : > "$nb/clip.mp4"
  # Sentinel shims again: assert the install/download commands are NEVER INVOKED, not merely that
  # the help text appears (the earlier string-only assertion passed on a build that printed the
  # help and then installed anyway — 1.15.0 review).
  for _cmd in sudo apt-get brew curl wget; do
    cat > "$nb/bin/$_cmd" <<SPY
#!/usr/bin/env bash
echo "$_cmd \$*" >> "$nb/invoked.log"
exit 0
SPY
    chmod +x "$nb/bin/$_cmd"
  done
  : > "$nb/invoked.log"
  _noff="$(PATH="$nb/bin" HOME="$nb" bash "$VBASCRIPT" --video "$nb/clip.mp4" --fps 2 --out "$nb/o" 2>&1 || true)"
  if grep -q 'does not install software, escalate privileges, or download binaries on its own' <<<"$_noff" \
     && grep -q 'VBA_ALLOW_INSTALL=1' <<<"$_noff" \
     && grep -q 'VBA_ALLOW_DOWNLOAD=1' <<<"$_noff" \
     && [[ ! -s "$nb/invoked.log" ]]; then
    pass "extract-frames invokes no installer/downloader without an opt-in, and names the opt-in"
  else
    fail "extract-frames consent check: invoked [$(tr '\n' ';' < "$nb/invoked.log")], said: ${_noff:0:200}"
  fi
  # The opt-in must actually reach the package manager (proving the gate isn't just dead code).
  : > "$nb/invoked.log"
  PATH="$nb/bin" HOME="$nb" VBA_ALLOW_INSTALL=1 bash "$VBASCRIPT" --video "$nb/clip.mp4" --fps 2 --out "$nb/o2" >/dev/null 2>&1 || true
  if grep -qE '^(apt-get|brew|sudo)' "$nb/invoked.log"; then
    pass "VBA_ALLOW_INSTALL=1 does reach the package manager (the gate is live, not dead code)"
  else
    fail "VBA_ALLOW_INSTALL=1 never invoked a package manager"
  fi
  rm -rf "$nb"
fi

# --- 4c. issue templates (if any) -----------------------------------------------------
section "issue templates"
it_found=0
for tmpl in .github/ISSUE_TEMPLATE/*.yml; do
  base="$(basename "$tmpl")"
  [[ "$base" == "config.yml" ]] && continue   # config.yml is settings, not a form
  it_found=1
  if [[ -s "$tmpl" ]] && grep -q '^name:' "$tmpl" && grep -q '^description:' "$tmpl"; then
    pass "issue form has name + description: $tmpl"
  else
    fail "issue form empty or missing name/description: $tmpl"
  fi
done
[[ $it_found -eq 1 ]] || skip "no issue form templates"

# The Plugin-feedback form's `plugin` dropdown must list every marketplace plugin (plus the
# "other / not sure" escape) — so the form can't silently fall behind a newly added plugin.
# Parsed without a YAML lib (keeps zero deps, like the checks above): pull the `id: plugin`
# dropdown's `options:` items and compare the set to marketplace.json's plugin names.
_FEEDBACK_FORM=".github/ISSUE_TEMPLATE/plugin-feedback.yml"
if [[ -s "$_FEEDBACK_FORM" ]]; then
  if python3 - "$_FEEDBACK_FORM" "$MP" <<'PY'
import json, re, sys
form, mp = sys.argv[1], sys.argv[2]
plugins = {p["name"] for p in json.load(open(mp))["plugins"]}
opts, in_plugin, in_opts = [], False, False
for ln in open(form).read().splitlines():
    s = ln.strip()
    if re.match(r"^id:\s*plugin\b", s):
        in_plugin = True
        continue
    if in_plugin:
        if not in_opts:
            if s.startswith("options:"):
                in_opts = True
            continue
        m = re.match(r"^-\s+(.*\S)\s*$", s)
        if m:
            opts.append(m.group(1).strip())
        elif s:               # a non-list line (e.g. validations:) ends the options block
            break
assert opts, "no `plugin` dropdown options found in the feedback form"
ESCAPE = {"other / not sure", "multiple plugins / cross-cutting"}   # cross-cutting reports (#92)
listed = set(opts) - ESCAPE
assert ESCAPE <= set(opts), "feedback form is missing an escape option (other / multiple plugins)"
assert listed == plugins, (
    f"feedback form plugin dropdown {sorted(listed)} != marketplace plugins {sorted(plugins)} "
    "— update .github/ISSUE_TEMPLATE/plugin-feedback.yml")
PY
  then
    pass "feedback form plugin dropdown is in sync with marketplace.json"
  else
    fail "feedback form plugin dropdown out of sync with marketplace.json (see error above)"
  fi
fi

# --- 4c2. release automation ----------------------------------------------------------
section "release automation"
RW=".github/workflows/release.yml"
if [[ -s "$RW" ]] && grep -q 'tags:' "$RW" && grep -q 'CHANGELOG.md' "$RW"; then
  pass "release workflow present (tag-triggered, reads CHANGELOG)"
else
  fail "release workflow missing or not wired to tags/CHANGELOG: $RW"
fi
# The README header Version must have a matching CHANGELOG section (so auto-notes won't be empty).
_hdr_ver="$(sed -n 's/^> \*\*Version:\*\* \([0-9][0-9.A-Za-z-]*\).*/\1/p' README.md | head -n1)"
if [[ -n "$_hdr_ver" ]] && grep -qF "## [$_hdr_ver]" CHANGELOG.md; then
  pass "CHANGELOG has a section for the current version ($_hdr_ver)"
else
  fail "no CHANGELOG '## [$_hdr_ver]' section for the README version"
fi
# P0-2: every plugin.json version must have a matching '## [version]' CHANGELOG heading, so the
# tag-driven release notes are never empty for a shipped plugin version.
for pj in plugins/*/.claude-plugin/plugin.json; do
  pv="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$pj")"
  pn="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["name"])' "$pj")"
  if grep -qF "## [$pv]" CHANGELOG.md; then
    pass "CHANGELOG documents $pn $pv"
  else
    fail "no CHANGELOG '## [$pv]' heading for $pn (every plugin version needs release notes)"
  fi
done
# 1.16.1: the buildwithclaude submission kit carries a manifest COPY for the video skill — it sat at
# 1.0.0 for fifteen releases. Keep its version in step with the real plugin.
_sub_pj="submissions/buildwithclaude/plugin.json"
if [[ -f "$_sub_pj" ]]; then
  _sv="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$_sub_pj")"
  _vv="$(python3 -c 'import json;print(json.load(open("plugins/video-bug-analyzer/.claude-plugin/plugin.json"))["version"])')"
  if [[ "$_sv" == "$_vv" ]]; then
    pass "buildwithclaude submission manifest matches video-bug-analyzer $_vv"
  else
    fail "submissions/buildwithclaude/plugin.json is $_sv, video-bug-analyzer is $_vv — sync it"
  fi
fi
# extract-frames.sh embeds VBA_VERSION as a standalone fallback (issues #51/#52/#53); it must
# stay in lockstep with the plugin's plugin.json so the feedback link never misreports the version.
_vba_pj="$(python3 -c 'import json;print(json.load(open("plugins/video-bug-analyzer/.claude-plugin/plugin.json"))["version"])')"
_vba_emb="$(sed -n 's/^VBA_VERSION="\([^"]*\)".*/\1/p' "$SCRIPT" | head -n1)"
if [[ -n "$_vba_emb" && "$_vba_emb" == "$_vba_pj" ]]; then
  pass "extract-frames.sh embedded VBA_VERSION ($_vba_emb) matches plugin.json"
else
  fail "VBA_VERSION '$_vba_emb' != plugin.json '$_vba_pj' (update the constant in extract-frames.sh)"
fi

# --- 4d. GitHub Pages landing page ----------------------------------------------------
section "GitHub Pages site"
if [[ -s index.html ]] \
   && grep -q 'Portka Tools' index.html \
   && grep -q 'plugin marketplace add cportka/claude-plugins' index.html; then
  pass "index.html exists with title + add command"
else
  fail "index.html missing, empty, or lacking key content"
fi
if [[ -f .nojekyll ]]; then
  pass ".nojekyll present (served as-is, no Jekyll build)"
else
  fail ".nojekyll missing (GitHub Pages may try to Jekyll-build the repo)"
fi
# 1.0.1: brand + web assets, and social/SEO meta in the page.
_assets_ok=1
for a in favicon.svg robots.txt sitemap.xml llms.txt assets/logo.svg assets/og.png assets/apple-touch-icon.png; do
  [[ -s "$a" ]] || { _assets_ok=0; echo "    missing/empty asset: $a"; }
done
if [[ "$_assets_ok" -eq 1 ]]; then pass "brand/web assets present (logo, favicon, og:image, robots, sitemap, llms.txt)"; else fail "one or more site assets missing"; fi
if grep -q 'og:image' index.html && grep -q 'theme-color' index.html && grep -q 'apple-touch-icon' index.html; then
  pass "index.html has social/SEO meta (og:image, theme-color, apple-touch-icon)"
else
  fail "index.html missing social/SEO meta"
fi
# Dogfood gate: our own site must pass our own evaluator with zero FAILs.
_self_eval="plugins/app-website-evaluator/skills/app-evaluation/scripts/evaluate-site.sh"
if [[ -x "$_self_eval" ]]; then
  if [[ "$(bash "$_self_eval" --dir . 2>/dev/null | grep -c 'FAIL')" -eq 0 ]]; then
    pass "dogfood: the Pages site passes app-website-evaluator with 0 FAILs"
  else
    fail "dogfood: app-website-evaluator reports FAILs on our own site"
  fi
else
  # No silent pass: if the evaluator moves or loses +x, the dogfood gate must go red, not vanish.
  fail "dogfood evaluator missing or not executable: $_self_eval"
fi

# --- 5. extraction script present + executable ----------------------------------------
section "extraction script present + executable"
if [[ -f "$SCRIPT" ]]; then
  pass "script exists: $SCRIPT"
  if [[ -x "$SCRIPT" ]]; then
    pass "script is executable"
  else
    fail "script is not executable (chmod +x needed)"
  fi
else
  fail "script not found: $SCRIPT"
fi

# --- 6. bash syntax check on all plugin scripts ---------------------------------------
section "bash syntax check"
scripts=()
while IFS= read -r -d '' sh; do
  scripts+=("$sh")
done < <(find plugins tests submissions scripts -name '*.sh' -print0 2>/dev/null)
for sh in "${scripts[@]}"; do
  if bash -n "$sh" 2>/dev/null; then
    pass "bash -n clean: $sh"
  else
    fail "bash syntax error: $sh"
  fi
done

# --- 7. --help works ------------------------------------------------------------------
section "extract-frames.sh --help"
if help_out="$(bash "$SCRIPT" --help 2>&1)" && grep -qi 'usage' <<<"$help_out"; then
  pass "--help exits 0 and prints usage"
else
  fail "--help did not exit 0 / print usage"
fi

# --- 8. missing --video error path ----------------------------------------------------
section "extract-frames.sh error path"
bash "$SCRIPT" >/dev/null 2>&1
code=$?
if [[ $code -eq 2 ]]; then
  pass "missing --video exits 2"
else
  fail "missing --video exited $code (expected 2)"
fi

# --- 9. shellcheck (optional) ---------------------------------------------------------
section "shellcheck"
if command -v shellcheck >/dev/null 2>&1; then
  # Run per-file checks CONCURRENTLY — this section was fully serial and cost ~15s (the two
  # biggest files alone ~13s); parallel, it's bound by the largest file (~9s saved per run,
  # twice per merge in CI). Findings still print (from the saved logs) and fail per-file.
  _scdir="$(mktemp -d)"
  _i=0
  for sh in "${scripts[@]}"; do
    ( shellcheck "$sh" > "$_scdir/$_i.log" 2>&1; echo $? > "$_scdir/$_i.rc" ) &
    _i=$((_i + 1))
  done
  wait
  _i=0
  for sh in "${scripts[@]}"; do
    if [[ "$(cat "$_scdir/$_i.rc" 2>/dev/null)" == "0" ]]; then
      pass "shellcheck clean: $sh"
    else
      cat "$_scdir/$_i.log"
      fail "shellcheck findings: $sh"
    fi
    _i=$((_i + 1))
  done
  rm -rf "$_scdir"
else
  skip "shellcheck not installed"
fi

# --- 10. end-to-end extraction (optional) ---------------------------------------------
section "end-to-end extraction"
if command -v ffmpeg >/dev/null 2>&1; then
  tmp="$(mktemp -d)"
  clip="$tmp/testclip.mp4"
  if ffmpeg -hide_banner -loglevel error -f lavfi \
       -i "testsrc=duration=3:size=320x240:rate=10" "$clip" -y 2>/dev/null; then
    # Dense mode: 1s window @ 5fps should yield several frames.
    if bash "$SCRIPT" --video "$clip" --start 1 --end 2 --fps 5 --out "$tmp/dense" >/dev/null 2>&1 \
       && [[ "$(find "$tmp/dense" -name '*.png' | wc -l)" -gt 0 ]]; then
      pass "dense mode produced frames"
    else
      fail "dense mode produced no frames"
    fi
    # Scene mode should run without error.
    if bash "$SCRIPT" --video "$clip" --scene 0.1 --out "$tmp/scene" >/dev/null 2>&1; then
      pass "scene mode ran successfully"
    else
      fail "scene mode errored"
    fi
    # 1.14.0 (#113): a window that yields nothing must SAY WHY (too-tight/past-EOF window), not
    # exit silently as if it succeeded — and each mode names ITS OWN knobs (--timestamps mode
    # must not blame --start/--end, which it never uses).
    bash "$SCRIPT" --video "$clip" --start 3.5 --end 3.6 --fps 2 --out "$tmp/zf" >/dev/null 2>"$tmp/zf.err" || true
    bash "$SCRIPT" --video "$clip" --timestamps 45 --out "$tmp/zft" >/dev/null 2>"$tmp/zft.err" || true
    if grep -q 'WARNING: 0 frames extracted' "$tmp/zf.err" \
       && grep -q 'the --start/--end window' "$tmp/zf.err" \
       && grep -q 'WARNING: 0 frames extracted' "$tmp/zft.err" \
       && grep -q 'are the --timestamps within' "$tmp/zft.err" \
       && ! grep -q 'the --start/--end window' "$tmp/zft.err"; then
      pass "0-frame extraction warns per mode with the right knobs (#113)"
    else
      fail "0-frame warning wrong (dense: $(tail -1 "$tmp/zf.err" 2>/dev/null); ts: $(tail -1 "$tmp/zft.err" 2>/dev/null))"
    fi
    # Contact-sheet mode: should tile frames into at least one contact_*.png.
    if bash "$SCRIPT" --video "$clip" --start 0 --end 3 --fps 4 --contact --out "$tmp/contact" >/dev/null 2>&1 \
       && [[ "$(find "$tmp/contact" -name 'contact_*.png' | wc -l)" -gt 0 ]]; then
      pass "contact-sheet mode produced a sheet"
    else
      fail "contact-sheet mode produced no sheet"
    fi
    # Timestamp mode: a burst + a before/after strip per timestamp.
    if bash "$SCRIPT" --video "$clip" --timestamps 1,2 --fps 6 --window 0.4 --out "$tmp/ts" >/dev/null 2>&1 \
       && [[ "$(find "$tmp/ts" -name 'ts01_[0-9]*.png' | wc -l)" -gt 0 ]] \
       && [[ -f "$tmp/ts/ts01_strip.png" ]]; then
      pass "timestamp mode produced burst + before/after strip"
    else
      fail "timestamp mode did not produce burst/strip"
    fi
    # --text contact preset: still produces a sheet.
    if bash "$SCRIPT" --video "$clip" --start 0 --end 3 --fps 4 --contact --text --out "$tmp/text" >/dev/null 2>&1 \
       && [[ "$(find "$tmp/text" -name 'contact_*.png' | wc -l)" -gt 0 ]]; then
      pass "--text contact preset produced a sheet"
    else
      fail "--text contact preset produced no sheet"
    fi
    # --strip: hstack two existing frames into strip.png (no --video).
    _f1="$(find "$tmp/dense" -name '*.png' | sort | head -n1)"
    _f2="$(find "$tmp/dense" -name '*.png' | sort | tail -n1)"
    if [[ -n "$_f1" && -n "$_f2" ]] \
       && bash "$SCRIPT" --strip "$_f1,$_f2" --out "$tmp/strip" >/dev/null 2>&1 \
       && [[ -f "$tmp/strip/strip.png" ]]; then
      pass "--strip stitched a before/after from existing frames"
    else
      fail "--strip did not produce strip.png"
    fi
    # --strip across MISMATCHED resolutions: a 320x240 frame + a 200x120 frame.
    ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=duration=1:size=200x120:rate=4" \
      "$tmp/small.mp4" -y 2>/dev/null || true
    bash "$SCRIPT" --video "$tmp/small.mp4" --start 0 --end 1 --fps 2 --out "$tmp/sm" >/dev/null 2>&1 || true
    _fsmall="$(find "$tmp/sm" -name '*.png' | sort | head -n1)"
    if [[ -n "$_f1" && -n "$_fsmall" ]] \
       && bash "$SCRIPT" --strip "$_f1,$_fsmall" --out "$tmp/strip2" >/dev/null 2>&1 \
       && [[ -f "$tmp/strip2/strip.png" ]]; then
      pass "--strip handles mismatched resolutions"
    else
      fail "--strip failed on mismatched resolutions"
    fi
    # Per-video default output dir: two clips run WITHOUT --out land in separate .frames/<name>.
    cp "$clip" "$tmp/clipA.mp4"; cp "$clip" "$tmp/clipB.mp4"
    ( cd "$tmp" && bash "$SCRIPT_ABS" --video clipA.mp4 --start 0 --end 1 --fps 3 >/dev/null 2>&1 )
    ( cd "$tmp" && bash "$SCRIPT_ABS" --video clipB.mp4 --start 0 --end 1 --fps 3 >/dev/null 2>&1 )
    if [[ -d "$tmp/.frames/clipA" && -d "$tmp/.frames/clipB" ]] \
       && [[ "$(find "$tmp/.frames/clipA" -name '*.png' | wc -l)" -gt 0 ]]; then
      pass "per-video default out dir keeps clips separate"
    else
      fail "per-video default out dir did not separate clips"
    fi
    # Sparse-capture warning: real 5fps source + --fps 30 should warn (needs ffprobe).
    if command -v ffprobe >/dev/null 2>&1; then
      ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=duration=2:size=320x240:rate=5" \
        "$tmp/slow.mp4" -y 2>/dev/null || true
      bash "$SCRIPT" --video "$tmp/slow.mp4" --start 0 --end 1 --fps 30 --out "$tmp/sp" \
        >/dev/null 2>"$tmp/sp.err" || true
      if grep -qi "won't add detail" "$tmp/sp.err"; then
        pass "sparse-capture warning fires when --fps exceeds real rate"
      else
        fail "sparse-capture warning did not fire"
      fi
      # Portrait contact: a tall source auto-drops to --cols 2 (issue #14).
      ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=duration=1:size=180x320:rate=4" \
        "$tmp/tall.mp4" -y 2>/dev/null || true
      bash "$SCRIPT" --video "$tmp/tall.mp4" --start 0 --end 1 --fps 2 --contact --out "$tmp/port" \
        >/dev/null 2>"$tmp/port.err" || true
      if grep -qi "Portrait capture: using --cols 2" "$tmp/port.err"; then
        pass "portrait source auto-drops to --cols 2"
      else
        fail "portrait auto-cols did not fire"
      fi
      # 1.14.0 (#112): portrait + --text drops to --cols 1 (2 portrait columns left phone-UI
      # text illegible even at 640px tiles); an explicit --cols always wins over the preset.
      bash "$SCRIPT" --video "$tmp/tall.mp4" --start 0 --end 1 --fps 2 --contact --text --out "$tmp/pt1" \
        >/dev/null 2>"$tmp/pt1.err" || true
      bash "$SCRIPT" --video "$tmp/tall.mp4" --start 0 --end 1 --fps 2 --contact --text --cols 3 --out "$tmp/pt3" \
        >/dev/null 2>"$tmp/pt3.err" || true
      if grep -qi 'Portrait + --text: using --cols 1' "$tmp/pt1.err" \
         && ! grep -qi 'using --cols 1' "$tmp/pt3.err"; then
        pass "portrait + --text drops to --cols 1; explicit --cols wins (#112)"
      else
        fail "portrait + --text cols-1 preset wrong"
      fi
      # 1.14.0 (#113): contact runs end with a tile->source mapping footer (tile px * factor =
      # --crop coords; tile N -> t), closing the sheet -> zoom loop without probe arithmetic.
      # It's read-guidance, so it lands on STDOUT with the other "how to read this" lines.
      # CROPPED sheets must NOT get it (the full-width ratio would convert coordinates wrongly —
      # review finding); they get the region note instead.
      bash "$SCRIPT" --video "$clip" --start 0 --end 2 --fps 2 --contact --out "$tmp/cmap" \
        >"$tmp/cmap.out" 2>/dev/null || true
      bash "$SCRIPT" --video "$clip" --start 0 --end 2 --fps 2 --contact --crop 80:40:0:0 --out "$tmp/cmapc" \
        >"$tmp/cmapc.out" 2>/dev/null || true
      if grep -q 'tile->source mapping' "$tmp/cmap.out" \
         && grep -q 'for --crop coords' "$tmp/cmap.out" \
         && ! grep -q 'tile->source mapping' "$tmp/cmapc.out" \
         && grep -q 'tiles show the --crop/--edge region' "$tmp/cmapc.out"; then
        pass "contact mapping footer on whole-frame sheets; region note on cropped ones (#113)"
      else
        fail "contact tile->source mapping footer gating wrong"
      fi
      # Legibility guard: a wide hi-res source warns that contact tiles will be illegible.
      ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=duration=1:size=1280x720:rate=4" \
        "$tmp/hires.mp4" -y 2>/dev/null || true
      bash "$SCRIPT" --video "$tmp/hires.mp4" --start 0 --end 1 --fps 2 --contact --out "$tmp/hi" \
        >/dev/null 2>"$tmp/hi.err" || true
      if grep -qi "illegible" "$tmp/hi.err"; then
        pass "legibility guard warns on heavy downscale"
      else
        fail "legibility guard did not warn"
      fi
    else
      skip "ffprobe not installed (sparse / portrait / legibility)"
    fi
    # --diff: frame-difference frames (tblend) — should produce diff_*.png.
    if bash "$SCRIPT" --video "$clip" --start 0 --end 2 --fps 4 --diff --out "$tmp/diff" >/dev/null 2>&1 \
       && [[ "$(find "$tmp/diff" -name 'diff_*.png' | wc -l)" -gt 0 ]]; then
      pass "--diff produced frame-difference images"
    else
      fail "--diff produced no diff frames"
    fi
    # --list-scenes: runs and exits 0 (a synthetic clip may have few/no cuts; just smoke it).
    if bash "$SCRIPT" --video "$clip" --list-scenes >/dev/null 2>&1; then
      pass "--list-scenes ran"
    else
      fail "--list-scenes errored"
    fi
    # --label: must not break extraction — frames are produced whether or not a font exists
    # (the drawtext probe degrades gracefully).
    if bash "$SCRIPT" --video "$clip" --start 0 --end 1 --fps 3 --label --out "$tmp/lab" >/dev/null 2>&1 \
       && [[ "$(find "$tmp/lab" -name 'frame_*.png' | wc -l)" -gt 0 ]]; then
      pass "--label still produces frames (burn-in best-effort)"
    else
      fail "--label broke extraction"
    fi
    # 1.11.0 (#96 review): the --timestamps on-frame label must burn SESSION time under --t0 (the docs
    # list it as a --t0 surface). The burst seeks to its own bstart (video-absolute), so the label
    # origin is bstart + T0 — NOT LBL_OFF (which folds in --start). Trace the emitted drawtext offset;
    # only assert when --label is actually supported here (a font resolved), else skip.
    _lbltrace="$(bash -x "$SCRIPT" --video "$clip" --timestamps 2.0 --label --t0 30 --out "$tmp/tslab" 2>&1 >/dev/null | grep -oE 'hms..[0-9]+\.[0-9]+' | head -1)"
    if [[ -z "$_lbltrace" ]]; then
      skip "--label not supported here (no font) — skipping --timestamps --t0 burn-in check"
    elif [[ "$_lbltrace" == 'hms\:31.500' ]]; then
      pass "--timestamps --label --t0 burns session time (bstart + T0) into the frame (#96 review)"
    else
      fail "--timestamps --label --t0 burned '$_lbltrace' (want hms\\:31.500 = bstart 1.5 + T0 30)"
    fi
    # --crop: crop a region before scaling — frames are produced and zoomed (issue #23).
    if bash "$SCRIPT" --video "$clip" --start 0 --end 1 --fps 3 --crop 120:80:10:10 --out "$tmp/crop" >/dev/null 2>&1 \
       && [[ "$(find "$tmp/crop" -name 'frame_*.png' | wc -l)" -gt 0 ]]; then
      pass "--crop produced frames from a cropped region"
    else
      fail "--crop broke extraction"
    fi
    # --blackdetect: a clip that is bright for 2s then black to EOF should report a PERMANENT
    # span (issue #25). Build it by concatenating testsrc + a black color source.
    if ffmpeg -hide_banner -loglevel error \
         -f lavfi -i "testsrc=duration=2:size=320x240:rate=10" \
         -f lavfi -i "color=c=black:size=320x240:rate=10:duration=2" \
         -filter_complex "[0:v][1:v]concat=n=2:v=1[v]" -map "[v]" "$tmp/black.mp4" -y 2>/dev/null; then
      _bd="$(bash "$SCRIPT" --video "$tmp/black.mp4" --blackdetect 2>/dev/null || true)"
      if grep -q 'black ' <<<"$_bd"; then
        pass "--blackdetect found the blacked-out span"
      else
        fail "--blackdetect found no black span"
      fi
      # ffprobe is present in CI, so the span to EOF should classify PERMANENT.
      if grep -q 'PERMANENT' <<<"$_bd"; then
        pass "--blackdetect classified the sustained span PERMANENT"
      else
        fail "--blackdetect did not classify the sustained span PERMANENT"
      fi
    else
      skip "could not build a black test clip (--blackdetect)"
    fi
    # --ocr-roi: OCR a region per frame into a t,text CSV (issue #27). Assert the pipeline
    # (ffmpeg crop+fps sampling -> tesseract -> CSV) regardless of exact OCR text: header plus
    # one data row per sampled frame. Needs tesseract; SKIP if it isn't installed.
    if command -v tesseract >/dev/null 2>&1; then
      _ocr="$(bash "$SCRIPT" --video "$clip" --start 0 --end 2 --fps 2 --ocr-roi 160:120:0:0 --ocr-digits 2>/dev/null || true)"
      if [[ "$(head -n1 <<<"$_ocr")" == "t,text" ]] \
         && [[ "$(grep -c '^[0-9]' <<<"$_ocr")" -ge 2 ]]; then
        pass "--ocr-roi emits a t,text timeline (header + rows)"
      else
        fail "--ocr-roi did not emit a valid t,text CSV"
      fi
    else
      skip "tesseract not installed (--ocr-roi e2e)"
    fi
    # --measure: a known 80x80 black box on white (200x200) should measure diam ~80 px and a
    # center near (100,100) (issue #29). The bounding-box logic doesn't need a real circle.
    if ! command -v python3 >/dev/null 2>&1; then
      skip "python3 not installed (--measure e2e)"
    elif ffmpeg -hide_banner -loglevel error -f lavfi -i "color=white:size=200x200:rate=5:duration=1" \
         -vf "drawbox=x=60:y=60:w=80:h=80:color=black:t=fill" "$tmp/box.mp4" -y 2>/dev/null; then
      _m="$(bash "$SCRIPT" --video "$tmp/box.mp4" --measure 200:200:0:0 --fps 2 2>/dev/null || true)"
      _mrow="$(grep -m1 '^[0-9]' <<<"$_m" || true)"
      _mdiam="$(awk -F, 'NR==1{print $4+0}' <<<"$_mrow")"   # diam_px (col 4)
      _mcx="$(awk -F, 'NR==1{print $7+0}' <<<"$_mrow")"     # cx (col 7 since dual pct cols)
      if [[ "$(head -n1 <<<"$_m")" == "t,w_px,h_px,diam_px,diam_pct_w,diam_pct_h,cx,cy,area_px,mean_luma,peak_luma" ]] \
         && [[ -n "$_mdiam" ]] && (( _mdiam >= 60 && _mdiam <= 110 )) \
         && (( _mcx >= 75 && _mcx <= 125 )); then
        pass "--measure reports a feature diameter + center (bounding box)"
      else
        fail "--measure did not measure the test box (diam=$_mdiam cx=$_mcx)"
      fi
    else
      skip "could not build a box test clip (--measure)"
    fi
    # --probe: portrait vs landscape clips report the right orientation + dimensions (issue #31).
    if ffmpeg -hide_banner -loglevel error -f lavfi -i "color=blue:size=80x120:rate=5:duration=1" \
         "$tmp/portrait.mp4" -y 2>/dev/null \
       && ffmpeg -hide_banner -loglevel error -f lavfi -i "color=blue:size=120x80:rate=5:duration=1" \
         "$tmp/land.mp4" -y 2>/dev/null; then
      _pp="$(bash "$SCRIPT" --video "$tmp/portrait.mp4" --probe 2>/dev/null || true)"
      _pl="$(bash "$SCRIPT" --video "$tmp/land.mp4" --probe 2>/dev/null || true)"
      if grep -q 'orientation: portrait' <<<"$_pp" && grep -q '80x120' <<<"$_pp" \
         && grep -q 'orientation: landscape' <<<"$_pl"; then
        pass "--probe reports dimensions + orientation"
      else
        fail "--probe did not report orientation correctly"
      fi
    else
      skip "could not build probe test clips (--probe)"
    fi
    # --palette: a solid-red clip should yield a reddish dominant swatch (issue #33). Needs
    # python3 (present in CI); assert a hex line whose red channel dominates.
    if ! command -v python3 >/dev/null 2>&1; then
      skip "python3 not installed (--palette e2e)"
    elif ffmpeg -hide_banner -loglevel error -f lavfi -i "color=red:size=64x64:rate=5:duration=1" \
         "$tmp/red.mp4" -y 2>/dev/null; then
      _pal="$(bash "$SCRIPT" --video "$tmp/red.mp4" --palette --colors 4 2>/dev/null || true)"
      _hex="$(grep -m1 -oE '#[0-9a-f]{6}' <<<"$_pal" | head -n1)"
      if [[ -n "$_hex" ]] \
         && (( 16#${_hex:1:2} > 16#${_hex:3:2} )) && (( 16#${_hex:1:2} > 16#${_hex:5:2} )); then
        pass "--palette extracts a dominant colour (red clip -> reddish swatch)"
      else
        fail "--palette did not extract a reddish swatch (got '$_hex')"
      fi
      # 1.14.0 (#113): both palette modes state the lossy-capture caveat (chroma subsampling shifts
      # colours) so art-direction hexes are read as approximate, not gospel.
      _pl_e="$(bash "$SCRIPT" --video "$tmp/red.mp4" --palette --colors 2 2>&1 >/dev/null || true)"
      _ot_e="$(bash "$SCRIPT" --video "$tmp/red.mp4" --palette --over-time --segments 2 --colors 2 2>&1 >/dev/null || true)"
      if grep -q 'chroma-subsampled' <<<"$_pl_e" && grep -q 'chroma-subsampled' <<<"$_ot_e"; then
        pass "--palette (+ --over-time) state the lossy-capture colour caveat (#113)"
      else
        fail "--palette chroma caveat missing (plain=$(grep -c chroma <<<"$_pl_e") ot=$(grep -c chroma <<<"$_ot_e"))"
      fi
      # 1.8.0 (#85): --palette --over-time prints the colour *arc* — one `t<sec>\t#hex...` line per
      # window, and distinct windows of a hue-sweeping clip must show DIFFERENT palettes (the -y fix:
      # a reused win.ppm must not leave a stale first-window frame in every row).
      if ffmpeg -hide_banner -loglevel error -f lavfi \
           -i "color=c=red:s=64x64:r=10:d=3,hue=H=2*PI*t/3" "$tmp/arc.mp4" -y 2>/dev/null; then
        _ot="$(bash "$SCRIPT" --video "$tmp/arc.mp4" --palette --over-time --segments 4 --colors 3 2>/dev/null || true)"
        _rows="$(grep -cE '^[0-9]' <<<"$_ot")"
        _w0="$(grep -E '^0\.000' <<<"$_ot" | head -1)"
        _w2="$(grep -E '^1\.500' <<<"$_ot" | head -1)"
        if [[ "$_rows" -eq 4 && -n "$_w0" && -n "$_w2" && "$_w0" != "$_w2" ]]; then
          pass "--palette --over-time prints a colour arc whose windows differ (#85)"
        else
          fail "--palette --over-time not a per-window arc (rows=$_rows, w0==w2? '$_w0' vs '$_w2')"
        fi
        # --loop-check: a seamless (static) clip reads ~0 diff and 'loops cleanly' + writes a strip;
        # a hue-sweeping clip reads a clear diff and 'seam visible'.
        _lcs="$(bash "$SCRIPT" --video "$tmp/red.mp4" --loop-check --out "$tmp/lcS" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' || true)"
        _lcn="$(bash "$SCRIPT" --video "$tmp/arc.mp4" --loop-check --out "$tmp/lcN" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' || true)"
        if grep -q 'loops cleanly' <<<"$_lcs" && [[ -f "$tmp/lcS/loopcheck.png" ]] \
           && grep -q 'seam visible' <<<"$_lcn"; then
          pass "--loop-check: seamless clip loops cleanly (+ strip), a sweeping clip flags a seam (#85)"
        else
          fail "--loop-check verdicts/strip not as expected (seamless='$(grep -o 'loops cleanly' <<<"$_lcs")' sweep='$(grep -o 'seam visible' <<<"$_lcn")')"
        fi
        # 1.8.0 (#85 review): a clip whose AUDIO outlasts the VIDEO must NOT (a) fabricate stale
        # colour-arc rows for windows past the video (clamp to the video stream duration + rm win.ppm),
        # nor (b) false-error in --loop-check by seeking a tail into the audio-only region.
        if ffmpeg -hide_banner -loglevel error -f lavfi -i "color=c=red:s=48x48:r=10:d=1,hue=H=2*PI*t" \
             -f lavfi -i "sine=frequency=440:d=6" -map 0:v -map 1:a "$tmp/av.mp4" -y 2>/dev/null; then
          _av="$(bash "$SCRIPT" --video "$tmp/av.mp4" --palette --over-time --segments 8 --colors 2 2>/dev/null || true)"
          _avuniq="$(grep -cE '^[0-9]' <<<"$_av")"
          _avdistinct="$(grep -E '^[0-9]' <<<"$_av" | cut -f2 | sort -u | grep -c .)"
          _avlc="$(bash "$SCRIPT" --video "$tmp/av.mp4" --loop-check --out "$tmp/lcav" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' || true)"
          if [[ "$_avuniq" -eq 8 && "$_avdistinct" -gt 1 ]] && ! grep -q 'could not extract' <<<"$_avlc"; then
            pass "--over-time/--loop-check survive audio-longer-than-video (no stale rows, no false error) (#85 review)"
          else
            fail "audio>video regressed (rows=$_avuniq distinct=$_avdistinct, loopcheck='$(grep -o 'could not extract' <<<"$_avlc")')"
          fi
        else
          skip "could not build an audio>video clip (#85 review)"
        fi
      else
        skip "could not build the arc test clip (--over-time / --loop-check)"
      fi
      # --over-time without --palette is a usage error (exit 2); dry-runs print, don't fetch.
      bash "$SCRIPT" --video "$tmp/red.mp4" --over-time >/dev/null 2>&1; _otrc=$?
      _otd="$(bash "$SCRIPT" --video "$tmp/red.mp4" --palette --over-time --dry-run 2>/dev/null || true)"
      _lcd="$(bash "$SCRIPT" --video "$tmp/red.mp4" --loop-check --dry-run 2>/dev/null || true)"
      if [[ "$_otrc" -eq 2 ]] && grep -q 'over-time' <<<"$_otd" && grep -q 'loopcheck.png' <<<"$_lcd"; then
        pass "--over-time requires --palette (exit 2); --over-time/--loop-check dry-runs print commands (#85)"
      else
        fail "--over-time guard / dry-runs wrong (rc=$_otrc)"
      fi
    else
      skip "could not build a red test clip (--palette)"
    fi
    # --ab: two clips identical for 1s then divergent (red vs blue) for 1s should score high SSIM
    # early and low SSIM late (issue #35). Build A=red(2s); B=red(1s)+blue(1s).
    if ffmpeg -hide_banner -loglevel error -f lavfi -i "color=red:size=160x120:rate=5:duration=2" \
         "$tmp/abA.mp4" -y 2>/dev/null \
       && ffmpeg -hide_banner -loglevel error \
         -f lavfi -i "color=red:size=160x120:rate=5:duration=1" \
         -f lavfi -i "color=blue:size=160x120:rate=5:duration=1" \
         -filter_complex "[0:v][1:v]concat=n=2:v=1[v]" -map "[v]" "$tmp/abB.mp4" -y 2>/dev/null; then
      _ab="$(bash "$SCRIPT" --video "$tmp/abA.mp4" --ab "$tmp/abB.mp4" --fps 4 2>/dev/null || true)"
      # an early row (t<1) near-identical, and a late row (t>=1) clearly divergent. (Flat-colour
      # SSIM stays ~0.77 even for red-vs-blue, so the "divergent" cutoff is generous.)
      _hi="$(awk -F, '$1<1 && $2>0.95{print;exit}' <<<"$_ab")"
      _lo="$(awk -F, '$1>=1 && $2<0.85{print;exit}' <<<"$_ab")"
      if [[ "$(head -n1 <<<"$_ab")" == "t,ssim" ]] && [[ -n "$_hi" ]] && [[ -n "$_lo" ]]; then
        pass "--ab flags where two clips diverge (high SSIM early, low late)"
      else
        fail "--ab divergence timeline not as expected (hi='$_hi' lo='$_lo')"
      fi
    else
      skip "could not build A/B test clips (--ab)"
    fi
    # --cadence: a clip whose unique content updates ~2x/s but is muxed at 20fps CFR should read
    # an effective cadence far below nominal, and localize it per window (issue #37). Needs python3.
    if ! command -v python3 >/dev/null 2>&1; then
      skip "python3 not installed (--cadence e2e)"
    elif ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=size=160x120:rate=2:duration=2" \
         -r 20 "$tmp/dup.mp4" -y 2>/dev/null; then
      _cad="$(bash "$SCRIPT" --video "$tmp/dup.mp4" --cadence 2>"$tmp/cad.err" || true)"
      _lowrow="$(awk -F, 'NR>1 && ($3+0)<=5 {print; exit}' <<<"$_cad")"
      if [[ "$(head -n1 <<<"$_cad")" == "t,unique_frames,fps" ]] \
         && [[ -n "$_lowrow" ]] && grep -q 'nominal 20' "$tmp/cad.err"; then
        pass "--cadence localizes low effective cadence vs nominal"
      else
        fail "--cadence timeline not as expected (lowrow='$_lowrow')"
      fi
      # 1.3.0 (#64): an UNSCOPED choppy scan hints to re-run with --start/--end; a scoped one doesn't.
      bash "$SCRIPT" --video "$tmp/dup.mp4" --cadence --start 0 --end 2 2>"$tmp/cads.err" >/dev/null || true
      if grep -q 'Whole clip scanned' "$tmp/cad.err" && ! grep -q 'Whole clip scanned' "$tmp/cads.err"; then
        pass "--cadence hints about scoping only on an unscoped scan"
      else
        fail "--cadence scoping hint wrong (unscoped/scoped)"
      fi
      # 1.4.1 (#70): a static/near-black pre-roll must not dominate "choppiest windows" — the dead
      # lead-in is detected + excluded from the ranking (with a note), and the freeze-gap pass still
      # catches the frozen splash. Build 3s black pre-roll + 2s animated content @20fps.
      if ffmpeg -hide_banner -loglevel error \
           -f lavfi -i "color=black:s=160x120:r=20:d=3" \
           -f lavfi -i "testsrc=s=160x120:r=20:d=2" \
           -filter_complex "[0:v][1:v]concat=n=2:v=1[v]" -map "[v]" "$tmp/preroll.mp4" -y 2>/dev/null; then
        bash "$SCRIPT" --video "$tmp/preroll.mp4" --cadence 2>"$tmp/pre.err" >/dev/null || true
        # the lead-in note fires; the choppiest list has no dead 0-fps window; the freeze gap is caught.
        _chop="$(sed -n '/Choppiest windows:/,/lead-in\|Whole clip/p' "$tmp/pre.err")"
        if grep -q 'static/near-black lead-in' "$tmp/pre.err" \
           && grep -q 'content starts' "$tmp/pre.err" \
           && ! grep -qE '0 unique in' <<<"$_chop" \
           && grep -qi 'frozen for' "$tmp/pre.err"; then
          pass "--cadence excludes a static pre-roll from choppiest windows + notes content start (#70)"
        else
          fail "--cadence pre-roll handling not as expected (#70)"
        fi
      else
        skip "could not build a pre-roll test clip (--cadence #70)"
      fi
      # 1.4.1 (#70 review): active content -> early FREEZE -> recovery must NOT be mistaken for
      # pre-roll — the frozen 0-fps windows are the real defect and must stay in the ranking.
      if ffmpeg -hide_banner -loglevel error \
           -f lavfi -i "testsrc2=s=160x120:r=25:d=0.4" \
           -f lavfi -i "color=c=blue:s=160x120:r=25:d=1.4" \
           -f lavfi -i "testsrc2=s=160x120:r=25:d=1.0" \
           -filter_complex "[0:v][1:v][2:v]concat=n=3:v=1[v]" -map "[v]" -r 25 "$tmp/earlyfreeze.mp4" -y 2>/dev/null; then
        bash "$SCRIPT" --video "$tmp/earlyfreeze.mp4" --cadence 2>"$tmp/ef.err" >/dev/null || true
        _efchop="$(sed -n '/Choppiest windows:/,/lead-in\|Whole clip/p' "$tmp/ef.err")"
        if ! grep -q 'static/near-black lead-in' "$tmp/ef.err" && grep -qE '0 unique in' <<<"$_efchop"; then
          pass "--cadence keeps early-freeze windows in the ranking (not misread as pre-roll, #70 review)"
        else
          fail "--cadence misread an early freeze as pre-roll (#70 review)"
        fi
      else
        skip "could not build an early-freeze clip (--cadence #70 review)"
      fi
      # 1.9.0 (#89): the report leads with a one-line verdict (worst freeze first — the most
      # actionable number); --freeze-min raises the freeze-gap threshold and rejects non-numbers.
      if ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=s=160x120:r=25:d=1" \
           -f lavfi -i "color=blue:s=160x120:r=25:d=1" -f lavfi -i "testsrc=s=160x120:r=25:d=1" \
           -filter_complex "[0:v][1:v][2:v]concat=n=3:v=1[v]" -map "[v]" "$tmp/vfreeze.mp4" -y 2>/dev/null; then
        bash "$SCRIPT" --video "$tmp/vfreeze.mp4" --stutter 2>"$tmp/vd.err" >/dev/null || true
        _vline="$(grep -n 'verdict:' "$tmp/vd.err" | head -1 | cut -d: -f1)"
        _sline="$(grep -n 'Stutter (cadence):' "$tmp/vd.err" | head -1 | cut -d: -f1)"
        if [[ -n "$_vline" && -n "$_sline" && "$_vline" -lt "$_sline" ]] \
           && grep -q 'verdict: .*ms freeze @' "$tmp/vd.err"; then
          pass "--stutter leads with a verdict line (worst freeze first) (#89)"
        else
          fail "--stutter verdict line missing/misplaced (#89)"
        fi
        bash "$SCRIPT" --video "$tmp/vfreeze.mp4" --stutter --freeze-min 2.0 2>"$tmp/fm.err" >/dev/null || true
        bash "$SCRIPT" --video "$tmp/vfreeze.mp4" --stutter --freeze-min banana >/dev/null 2>&1; _fmrc=$?
        if grep -q 'No sustained freeze gaps (>= 2.0s)' "$tmp/fm.err" && [[ "$_fmrc" -eq 2 ]]; then
          pass "--freeze-min raises the freeze threshold and rejects non-numeric values (#89)"
        else
          fail "--freeze-min knob wrong (rc=$_fmrc)"
        fi
        # 1.10.0 (#94): --marks correlates app performance.mark entries with the freeze timeline —
        # the verdict + freeze lines name the best-aligned mark (and ignore an unrelated one).
        printf '[{"name":"init","tMs":100,"durMs":50},{"name":"fullCompile","tMs":950,"durMs":330}]\n' > "$tmp/marks.json"
        bash "$SCRIPT" --video "$tmp/vfreeze.mp4" --stutter --marks "$tmp/marks.json" 2>"$tmp/mk.err" >/dev/null || true
        bash "$SCRIPT" --video "$tmp/vfreeze.mp4" --marks "$tmp/marks.json" >/dev/null 2>&1; _mk1=$?
        printf 'not json\n' > "$tmp/bad.json"
        bash "$SCRIPT" --video "$tmp/vfreeze.mp4" --stutter --marks "$tmp/bad.json" >/dev/null 2>&1; _mk2=$?
        if grep -q "verdict: .*aligns with mark 'fullCompile'" "$tmp/mk.err" \
           && ! grep -q "aligns with mark 'init'" "$tmp/mk.err" \
           && grep -q "frozen for .*aligns with mark 'fullCompile'" "$tmp/mk.err" \
           && [[ "$_mk1" -eq 2 && "$_mk2" -eq 2 ]]; then
          pass "--marks aligns the right app mark with the freeze (verdict + gap list); guards clean (#94)"
        else
          fail "--marks correlation wrong (guards: no-stutter=$_mk1 badjson=$_mk2)"
        fi
        # 1.11.0 (#96): --t0 offsets EVERY reported timestamp into a multi-part session's own clock.
        # The same freeze reads +30s under --t0 30, and marks given in session time then still align;
        # a non-numeric --t0 is rejected. It relabels times only — the ffmpeg seek is unchanged.
        bash "$SCRIPT" --video "$tmp/vfreeze.mp4" --stutter --t0 30 2>"$tmp/t0.err" >/dev/null || true
        printf '[{"name":"fullCompile","tMs":30950,"durMs":330}]\n' > "$tmp/m30.json"
        bash "$SCRIPT" --video "$tmp/vfreeze.mp4" --stutter --t0 30 --marks "$tmp/m30.json" 2>"$tmp/t0m.err" >/dev/null || true
        bash "$SCRIPT" --video "$tmp/vfreeze.mp4" --stutter --t0 abc >/dev/null 2>&1; _t0rc=$?
        if grep -q 'verdict: .*freeze @31\.[0-9]' "$tmp/t0.err" \
           && ! grep -q 'freeze @1\.[0-9]' "$tmp/t0.err" \
           && grep -q "@31\.[0-9]*s frozen for .*aligns with mark 'fullCompile'" "$tmp/t0m.err" \
           && [[ "$_t0rc" -eq 2 ]]; then
          pass "--t0 offsets reported timestamps into session time; session-time marks still align; rejects non-numeric (#96)"
        else
          fail "--t0 offset/marks/guard wrong (rc=$_t0rc)"
        fi
      else
        skip "could not build a freeze clip (--stutter verdict #89)"
      fi
    else
      skip "could not build a cadence test clip (--cadence)"
    fi
    # 1.9.0 (#85 review): --palette --segments without --over-time errors instead of silently
    # ignoring --segments (the wrong-mode footgun from the other direction).
    bash "$SCRIPT" --video "$clip" --palette --segments 8 >/dev/null 2>&1; _sgrc=$?
    if [[ "$_sgrc" -eq 2 ]]; then
      pass "--palette --segments without --over-time is rejected, not silently ignored (#85 review)"
    else
      fail "--segments-without---over-time guard missing (rc=$_sgrc, want 2)"
    fi
    # --stack (1.3.0, #62): crop a band and tile it vertically across time -> stack_0001.png.
    if bash "$SCRIPT" --video "$clip" --stack --crop 80:40:0:0 --fps 4 --out "$tmp/stk" >/dev/null 2>&1 \
       && [[ -f "$tmp/stk/stack_0001.png" ]]; then
      pass "--stack produced a vertical ROI time-stack"
    else
      fail "--stack did not produce stack_0001.png"
    fi
    # 1.14.0 (#112): --edge side:px is a coord-free crop shorthand. It must resolve BEFORE
    # --stack's needs-a-crop check (the pairing it exists for — this was broken until the
    # conversion moved above validation), convert every side, and reject conflicts/garbage.
    _ed="$(bash "$SCRIPT" --video "$clip" --stack --edge right:60 --fps 4 --dry-run 2>&1 || true)"
    _edb="$(bash "$SCRIPT" --video "$clip" --edge bottom:24 --dry-run 2>&1 || true)"
    bash "$SCRIPT" --video "$clip" --edge right:60 --crop 10:10:0:0 --dry-run >/dev/null 2>&1; _edc=$?
    bash "$SCRIPT" --video "$clip" --edge diagonal:60 --dry-run >/dev/null 2>&1; _eds=$?
    bash "$SCRIPT" --video "$clip" --edge right:x --dry-run >/dev/null 2>&1; _edx=$?
    if grep -q -- '--edge right:60 -> crop 60:ih:iw-60:0' <<<"$_ed" \
       && ! grep -q 'needs --crop' <<<"$_ed" \
       && grep -q 'crop=60:ih:iw-60:0' <<<"$_ed" \
       && grep -q 'crop iw:24:0:ih-24' <<<"$_edb" \
       && [[ "$_edc" -eq 2 && "$_eds" -eq 2 && "$_edx" -eq 2 ]]; then
      pass "--edge converts side:px to a crop, pairs with --stack, validates input (#112)"
    else
      fail "--edge conversion/validation wrong (rc: +crop=$_edc side=$_eds px=$_edx)"
    fi
    # A real --stack --edge run must actually produce the stack sheet.
    if bash "$SCRIPT" --video "$clip" --stack --edge right:60 --fps 4 --out "$tmp/stke" >/dev/null 2>&1 \
       && [[ -f "$tmp/stke/stack_0001.png" ]]; then
      pass "--stack --edge produces the edge-band time-stack (#112)"
    else
      fail "--stack --edge did not produce stack_0001.png (#112)"
    fi
    # 1.14.0 (#113): --unique keeps ONLY the deduped poses (mpdecimate survivors) + a cadence
    # verdict. A 3-colour concat has exactly 3 distinct frames; a static clip reads 1; the CSV
    # header is frame,t; dry-run prints the mpdecimate command.
    if ! command -v python3 >/dev/null 2>&1; then
      skip "python3 not installed (--unique e2e)"
    elif ffmpeg -hide_banner -loglevel error \
           -f lavfi -i "color=red:s=160x120:rate=10:duration=1" \
           -f lavfi -i "color=green:s=160x120:rate=10:duration=1" \
           -f lavfi -i "color=blue:s=160x120:rate=10:duration=1" \
           -filter_complex "[0:v][1:v][2:v]concat=n=3:v=1[v]" -map "[v]" "$tmp/uposes.mp4" -y 2>/dev/null \
         && ffmpeg -hide_banner -loglevel error -f lavfi \
           -i "color=gray:s=160x120:rate=10:duration=1" "$tmp/ustatic.mp4" -y 2>/dev/null; then
      bash "$SCRIPT" --video "$tmp/uposes.mp4" --unique --out "$tmp/uq" >"$tmp/uq.out" 2>"$tmp/uq.err" || true
      _uqn="$(find "$tmp/uq" -name 'uniq_*.png' | wc -l)"
      _uqs="$(bash "$SCRIPT" --video "$tmp/ustatic.mp4" --unique --out "$tmp/uqs" 2>&1 >/dev/null || true)"
      _uqd="$(bash "$SCRIPT" --video "$tmp/uposes.mp4" --unique --dry-run 2>&1 || true)"
      if grep -q 'unique: region content changes every' "$tmp/uq.err" \
         && grep -q '3 unique frames' "$tmp/uq.err" \
         && [[ "$_uqn" -eq 3 ]] \
         && [[ "$(head -n1 "$tmp/uq.out")" == "frame,t" ]] \
         && grep -q '1 distinct frame' <<<"$_uqs" \
         && grep -q 'mpdecimate' <<<"$_uqd"; then
        pass "--unique dedups to the distinct poses + cadence verdict; static clip reads 1 (#113)"
      else
        fail "--unique wrong (n=$_uqn static='$(head -1 <<<"$_uqs")')"
      fi
      # Review findings: at the 200-frame cap the CSV must name only files that EXIST (showinfo
      # logs a few pts past -frames:v), and a hard ffmpeg failure (--edge wider than the frame)
      # must error out, not read as "no frames survived dedup".
      # Temporal noise makes EVERY frame differ (bare testsrc's small moving regions let
      # mpdecimate drop ~half, never reaching the cap — verified while writing this test).
      if ffmpeg -hide_banner -loglevel error -f lavfi \
           -i "testsrc=duration=8:size=160x120:rate=30" -vf "noise=alls=40:allf=t" "$tmp/ulong.mp4" -y 2>/dev/null; then
        bash "$SCRIPT" --video "$tmp/ulong.mp4" --unique --out "$tmp/uqcap" >"$tmp/uqcap.out" 2>"$tmp/uqcap.err" || true
        _uqcn="$(find "$tmp/uqcap" -name 'uniq_*.png' | wc -l)"
        _uqcr="$(grep -c ',' "$tmp/uqcap.out")"   # data rows + header
        if [[ "$_uqcn" -eq 200 ]] && [[ "$_uqcr" -eq 201 ]] \
           && grep -q 'capped at 200' "$tmp/uqcap.err"; then
          pass "--unique at the cap: CSV rows == written files (200) + cap note (review)"
        else
          fail "--unique cap reconciliation wrong (files=$_uqcn csv_lines=$_uqcr)"
        fi
      else
        skip "could not build the long --unique clip (cap test)"
      fi
      bash "$SCRIPT" --video "$tmp/uposes.mp4" --unique --edge right:2000 --out "$tmp/uqerr" \
        >/dev/null 2>"$tmp/uqerr.err"; _uqerc=$?
      if [[ "$_uqerc" -ne 0 ]] && grep -q "unique's ffmpeg pass failed" "$tmp/uqerr.err" \
         && ! grep -q 'no frames survived dedup' "$tmp/uqerr.err"; then
        pass "--unique surfaces an ffmpeg failure (oversized --edge) instead of a static misdiagnosis (review)"
      else
        fail "--unique failure path wrong (rc=$_uqerc: $(tail -1 "$tmp/uqerr.err" 2>/dev/null))"
      fi
    else
      skip "could not build --unique test clips (#113)"
    fi
    # Collision guard (1.3.0, #64): a second run into a dir that already has PNGs must NOT
    # overwrite — it redirects into a mode+window subdir and says so.
    bash "$SCRIPT" --video "$clip" --start 0 --end 1 --fps 3 --out "$tmp/coll" >/dev/null 2>&1
    _first_count="$(find "$tmp/coll" -maxdepth 1 -name 'frame_*.png' | wc -l)"
    _first_sum="$(cksum < "$tmp/coll/frame_0001.png" 2>/dev/null | cut -d' ' -f1)"
    bash "$SCRIPT" --video "$clip" --start 1 --end 2 --fps 3 --out "$tmp/coll" >/dev/null 2>"$tmp/coll.err"
    _first_sum_after="$(cksum < "$tmp/coll/frame_0001.png" 2>/dev/null | cut -d' ' -f1)"
    if grep -q 'previous run' "$tmp/coll.err" \
       && [[ "$_first_sum" == "$_first_sum_after" ]] \
       && [[ -d "$tmp/coll/dense_1-2" ]] \
       && [[ "$(find "$tmp/coll/dense_1-2" -name 'frame_*.png' | wc -l)" -gt 0 ]]; then
      pass "output-collision guard preserves the first run and redirects the second (#64)"
    else
      fail "collision guard failed (count=$_first_count sum $_first_sum->$_first_sum_after)"
    fi
    # A THIRD run with the SAME mode+window must not clobber the redirect subdir either — it
    # bumps a counter (review finding on the initial #64 fix).
    _sub_sum="$(cksum < "$tmp/coll/dense_1-2/frame_0001.png" 2>/dev/null | cut -d' ' -f1)"
    bash "$SCRIPT" --video "$clip" --start 1 --end 2 --fps 5 --out "$tmp/coll" >/dev/null 2>&1
    _sub_sum_after="$(cksum < "$tmp/coll/dense_1-2/frame_0001.png" 2>/dev/null | cut -d' ' -f1)"
    if [[ "$_sub_sum" == "$_sub_sum_after" ]] && [[ -d "$tmp/coll/dense_1-2_2" ]]; then
      pass "collision guard counter-suffixes a same-mode+window rerun (dense_1-2_2)"
    else
      fail "same-window rerun clobbered the redirect subdir"
    fi
    # Analysis modes write no PNGs — the guard must NOT fire (no junk dir, no misleading note).
    bash "$SCRIPT" --video "$clip" --cadence --out "$tmp/coll" >/dev/null 2>"$tmp/coll2.err" || true
    if ! grep -q 'previous run' "$tmp/coll2.err" && [[ ! -d "$tmp/coll/dense_0-end" ]]; then
      pass "collision guard skips PNG-less analysis modes (--cadence)"
    else
      fail "collision guard misfired on --cadence"
    fi
    # Glob metacharacters in the video name must not bypass the guard (find, not compgen -G).
    cp "$clip" "$tmp/clip [1].mp4"
    ( cd "$tmp" && bash "$SCRIPT_ABS" --video "clip [1].mp4" --start 0 --end 1 --fps 3 >/dev/null 2>&1 )
    _g_sum="$(cksum < "$tmp/.frames/clip [1]/frame_0001.png" 2>/dev/null | cut -d' ' -f1)"
    ( cd "$tmp" && bash "$SCRIPT_ABS" --video "clip [1].mp4" --start 1 --end 2 --fps 3 >/dev/null 2>&1 )
    _g_sum_after="$(cksum < "$tmp/.frames/clip [1]/frame_0001.png" 2>/dev/null | cut -d' ' -f1)"
    if [[ -n "$_g_sum" && "$_g_sum" == "$_g_sum_after" ]]; then
      pass "collision guard is glob-safe (bracketed video names still protected)"
    else
      fail "glob-metachar video name bypassed the collision guard ($_g_sum -> $_g_sum_after)"
    fi
    # --stutter (alias for --cadence) + freeze gaps: a 1s FROZEN span should be reported as a freeze
    # gap, and the alias must still emit the cadence CSV (issue #56). Needs python3 + freezedetect.
    if ! command -v python3 >/dev/null 2>&1; then
      skip "python3 not installed (--stutter e2e)"
    elif ffmpeg -hide_banner -loglevel error \
         -f lavfi -i "testsrc=size=160x120:rate=20:duration=1" \
         -f lavfi -i "color=c=blue:size=160x120:rate=20:duration=1" \
         -f lavfi -i "testsrc=size=160x120:rate=20:duration=1" \
         -filter_complex "[0:v][1:v][2:v]concat=n=3:v=1[v]" -map "[v]" "$tmp/stall.mp4" -y 2>/dev/null; then
      _st="$(bash "$SCRIPT" --video "$tmp/stall.mp4" --stutter 2>"$tmp/st.err" || true)"
      if [[ "$(head -n1 <<<"$_st")" == "t,unique_frames,fps" ]] && grep -qi 'frozen for' "$tmp/st.err"; then
        pass "--stutter alias works and reports a freeze gap on a frozen span"
      else
        fail "--stutter did not report a freeze gap (err: $(grep -i 'freeze\|frozen' "$tmp/st.err" | head -1))"
      fi
      # a continuously-changing clip should report no sustained freeze gaps.
      if ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=size=160x120:rate=20:duration=2" "$tmp/cont.mp4" -y 2>/dev/null; then
        bash "$SCRIPT" --video "$tmp/cont.mp4" --stutter 2>"$tmp/st2.err" >/dev/null || true
        if grep -qi 'No sustained freeze gaps' "$tmp/st2.err"; then
          pass "--stutter reports no freeze gaps on a continuous clip"
        else
          fail "--stutter freeze-gap negative case not as expected"
        fi
      fi
    else
      skip "could not build a stall test clip (--stutter)"
    fi
    # --pacing: read per-frame timestamps -> interval timeline (1.2.0; ffprobe + python3). A normal
    # 10fps CFR clip yields the t,interval_ms header and a "Pacing: median ~100 ms" headline.
    if command -v ffprobe >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
      _pace="$(bash "$SCRIPT" --video "$clip" --pacing 2>"$tmp/pace.err" || true)"
      if [[ "$(head -n1 <<<"$_pace")" == "t,interval_ms" ]] && grep -q 'Pacing: median' "$tmp/pace.err"; then
        pass "--pacing emits a t,interval_ms timeline + median/p95/max headline"
      else
        fail "--pacing timeline not as expected"
      fi
      # 1.11.0 (#96 review): --t0 must relabel --pacing times into session time (the docs promise it).
      # --pacing reads whole-file pts (ignores --start), so the shift is T0-only. First CSV row and the
      # "max @" headline both move by +30; the interval durations (deltas) are unchanged.
      _p0="$(bash "$SCRIPT" --video "$clip" --pacing 2>/dev/null | sed -n '2p' | cut -d, -f1)"
      _pt="$(bash "$SCRIPT" --video "$clip" --pacing --t0 30 2>/dev/null | sed -n '2p' | cut -d, -f1)"
      if [[ -n "$_p0" && -n "$_pt" ]] \
         && awk -v a="$_p0" -v b="$_pt" 'BEGIN{exit !(b-a > 29.9 && b-a < 30.1)}'; then
        pass "--pacing --t0 shifts reported times into session time (#96 review)"
      else
        fail "--pacing --t0 did not offset times (t0=0 row=$_p0, t0=30 row=$_pt)"
      fi
    else
      skip "ffprobe/python3 not available (--pacing e2e)"
    fi
    # --motion: a static segment then a moving one should read ~0 motion early and a clear spike
    # later (issue #39). Build gray(1s)+testsrc(1s). Needs python3.
    if ! command -v python3 >/dev/null 2>&1; then
      skip "python3 not installed (--motion e2e)"
    elif ffmpeg -hide_banner -loglevel error \
         -f lavfi -i "color=gray:size=160x120:rate=10:duration=1" \
         -f lavfi -i "testsrc=size=160x120:rate=10:duration=1" \
         -filter_complex "[0:v][1:v]concat=n=2:v=1[v]" -map "[v]" "$tmp/mot.mp4" -y 2>/dev/null; then
      _mot="$(bash "$SCRIPT" --video "$tmp/mot.mp4" --motion --fps 10 2>/dev/null || true)"
      _still="$(awk -F, 'NR>1 && $1<0.9 && ($2+0)<1 {print; exit}' <<<"$_mot")"   # near-zero in static span
      _moved="$(awk -F, 'NR>1 && ($2+0)>5 {print; exit}' <<<"$_mot")"             # a clear motion spike
      if [[ "$(head -n1 <<<"$_mot")" == "t,motion" ]] && [[ -n "$_still" ]] && [[ -n "$_moved" ]]; then
        pass "--motion reads ~0 in a static span and spikes on motion"
      else
        fail "--motion timeline not as expected (still='$_still' moved='$_moved')"
      fi
      # 1.3.1 (#66): a near-static (solid) clip reads under the amplitude floor. Unscoped, the
      # headline hints to --crop the region; with --crop it reports the region itself as static.
      if ffmpeg -hide_banner -loglevel error -f lavfi -i "color=gray:size=160x120:rate=10:duration=1" "$tmp/flat.mp4" -y 2>/dev/null; then
        _mflat="$(bash "$SCRIPT" --video "$tmp/flat.mp4" --motion --fps 5 2>&1 >/dev/null || true)"
        _mflatc="$(bash "$SCRIPT" --video "$tmp/flat.mp4" --motion --crop 40:40:0:0 --fps 5 2>&1 >/dev/null || true)"
        if grep -qi 'Re-run with --crop' <<<"$_mflat" && grep -qi 'cropped region' <<<"$_mflatc"; then
          pass "--motion hints --crop on near-zero amplitude, calls a cropped region static (#66)"
        else
          fail "--motion amplitude-floor hint not as expected (#66)"
        fi
      else
        skip "could not build a flat clip (--motion amplitude floor)"
      fi
    else
      skip "could not build a motion test clip (--motion)"
    fi
    # 1.12.0 (#102): --stall is the counterpart to --stutter — it flags a sustained NO-CHANGE span
    # (hang/loop/dead canvas) that a jank detector reads as "smooth". A fully-static clip verdicts
    # STALL (entire clip); a moving clip does not. Needs python3.
    if command -v python3 >/dev/null 2>&1; then
      if ffmpeg -hide_banner -loglevel error -f lavfi -i "color=gray:size=160x120:rate=10:duration=3" "$tmp/hang.mp4" -y 2>/dev/null \
         && ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=size=160x120:rate=10:duration=3" "$tmp/live.mp4" -y 2>/dev/null; then
        _stall="$(bash "$SCRIPT" --video "$tmp/hang.mp4" --stall --fps 10 --stall-min 1 2>&1 >/dev/null || true)"
        _nostall="$(bash "$SCRIPT" --video "$tmp/live.mp4" --stall --fps 10 --stall-min 1 2>&1 >/dev/null || true)"
        if grep -q 'STALL: the ENTIRE clip is near-identical' <<<"$_stall" \
           && grep -qi 'No sustained stall' <<<"$_nostall"; then
          pass "--stall flags a fully-static clip as a hang; clears a moving one (#102)"
        else
          fail "--stall detection not as expected (#102)"
        fi
      else
        skip "could not build stall test clips (#102)"
      fi
      # 1.12.0 (#102): --whiteout flags blown-highlight spans (mean luma high) and, as a companion,
      # black dropouts (mean luma low), each with a timestamp + duration; --t0 shifts them.
      if ffmpeg -hide_banner -loglevel error \
           -f lavfi -i "color=gray:size=160x120:rate=10:duration=1" \
           -f lavfi -i "color=white:size=160x120:rate=10:duration=1" \
           -f lavfi -i "color=gray:size=160x120:rate=10:duration=1" \
           -filter_complex "[0:v][1:v][2:v]concat=n=3:v=1[v]" -map "[v]" "$tmp/flash.mp4" -y 2>/dev/null \
         && ffmpeg -hide_banner -loglevel error \
           -f lavfi -i "color=gray:size=160x120:rate=10:duration=1" \
           -f lavfi -i "color=black:size=160x120:rate=10:duration=1" \
           -f lavfi -i "color=gray:size=160x120:rate=10:duration=1" \
           -filter_complex "[0:v][1:v][2:v]concat=n=3:v=1[v]" -map "[v]" "$tmp/drop.mp4" -y 2>/dev/null; then
        _wo="$(bash "$SCRIPT" --video "$tmp/flash.mp4" --whiteout --fps 10 2>&1 >/dev/null || true)"
        _wot0="$(bash "$SCRIPT" --video "$tmp/flash.mp4" --whiteout --fps 10 --t0 30 2>&1 >/dev/null || true)"
        _drp="$(bash "$SCRIPT" --video "$tmp/drop.mp4" --whiteout --fps 10 2>&1 >/dev/null || true)"
        if grep -qi 'Whiteout(s)' <<<"$_wo" && grep -qE '@[0-9.]+s-@[0-9.]+s: [0-9]+ ms, peak luma' <<<"$_wo" \
           && grep -qE '@3[0-9]\.[0-9]+s-@3[0-9]\.[0-9]+s' <<<"$_wot0" \
           && grep -qi 'Black dropout(s)' <<<"$_drp"; then
          pass "--whiteout flags a blown-highlight span and a black dropout (+ --t0 shift) (#102)"
        else
          fail "--whiteout detection not as expected (#102)"
        fi
      else
        skip "could not build whiteout test clips (#102)"
      fi
      # 1.16.0 (#124): a live-recorded container (MediaRecorder WebM) declares no duration and no
    # avg_frame_rate. Previously --probe printed "duration: 0.00s" and the cadence header vanished
    # entirely, so a whole class of browser-captured clips silently got less output. Both must now
    # recover from packet timestamps. (Built by stripping the duration/rate metadata from a clip.)
    # The fixture MUST be written to a non-seekable stream (a pipe): that is what stops the muxer
    # seeking back to stamp the duration into the header, which is exactly how a browser
    # MediaRecorder file arrives. Writing to a regular file yields a normal duration and the test
    # would pass without ever exercising the fallback (caught while writing this).
    if ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=duration=2:size=160x120:rate=10" \
         -c:v libvpx -deadline realtime -f webm pipe:1 > "$tmp/nodur.webm" 2>/dev/null \
       && [[ -s "$tmp/nodur.webm" ]] \
       && [[ -z "$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$tmp/nodur.webm" 2>/dev/null | grep -E '^[0-9]' || true)" ]]; then
      _pw="$(bash "$SCRIPT" --video "$tmp/nodur.webm" --probe 2>/dev/null || true)"
      _cw="$(bash "$SCRIPT" --video "$tmp/nodur.webm" --probe 2>&1 >/dev/null || true)"
      _pdur="$(sed -n 's/^duration: \([0-9.]*\)s/\1/p' <<<"$_pw" | head -1)"
      if [[ -n "$_pdur" ]] && awk -v d="${_pdur:-0}" 'BEGIN{exit !(d+0 > 0.5)}' \
         && grep -q 'measured from packet timestamps' <<<"$_pw" \
         && grep -q 'playback cadence:' <<<"$_cw"; then
        pass "duration recovers from packet timestamps on a live-recorded container (#124)"
      else
        fail "no-duration container handling wrong (probe duration='$_pdur')"
      fi
    else
      skip "could not build a header-less WebM fixture (#124 duration fallback)"
    fi
    # 1.16.0 (#124): a DARK-SCENE washout. The reported miss was a full-frame flash at mean luma
      # 218 on a median-44 scene reported as "No whiteout" because the cutoff was absolute-only.
      # Here the flash peaks around 150 — below ANY absolute cutoff — so only the relative rule
      # (>= --white-rel x the clip's own median, floored at 140) can catch it.
      if ffmpeg -hide_banner -loglevel error \
           -f lavfi -i "color=0x141414:s=160x120:rate=10:duration=2" \
           -f lavfi -i "color=0xa0a0a0:s=160x120:rate=10:duration=1" \
           -f lavfi -i "color=0x141414:s=160x120:rate=10:duration=2" \
           -filter_complex "[0:v][1:v][2:v]concat=n=3:v=1[v]" -map "[v]" "$tmp/darkwash.mp4" -y 2>/dev/null; then
        _dw="$(bash "$SCRIPT" --video "$tmp/darkwash.mp4" --whiteout --fps 10 2>&1 >/dev/null || true)"
        # Same clip with the relative rule disabled must NOT flag it (proves the rule is what fires).
        _dwoff="$(bash "$SCRIPT" --video "$tmp/darkwash.mp4" --whiteout --fps 10 --white-rel 99 2>&1 >/dev/null || true)"
        if grep -qi 'Whiteout(s)' <<<"$_dw" && grep -q 'the clip median' <<<"$_dw" \
           && grep -qi 'No whiteout' <<<"$_dwoff"; then
          pass "--whiteout catches a dark-scene washout via the relative rule (#124)"
        else
          fail "--whiteout relative detection wrong (#124)"
        fi
      else
        skip "could not build the dark-scene washout clip (#124)"
      fi
      # 1.16.0 (#124): a near-miss must be stated as an actionable next step, not a bare verdict.
      if ffmpeg -hide_banner -loglevel error \
           -f lavfi -i "color=0x808080:s=160x120:rate=10:duration=2" \
           -f lavfi -i "color=0xb4b4b4:s=160x120:rate=10:duration=1" \
           -filter_complex "[0:v][1:v]concat=n=2:v=1[v]" -map "[v]" "$tmp/nearmiss.mp4" -y 2>/dev/null; then
        _nm="$(bash "$SCRIPT" --video "$tmp/nearmiss.mp4" --whiteout --fps 10 2>&1 >/dev/null || true)"
        if grep -q 'NEAR-MISS' <<<"$_nm" && grep -q -- '--white-thresh' <<<"$_nm"; then
          pass "--whiteout reports a near-miss with the exact re-run knob (#124)"
        else
          fail "--whiteout near-miss message missing (#124)"
        fi
      else
        skip "could not build the near-miss clip (#124)"
      fi
      # 1.12.0 (#102): the numeric knobs reject garbage up front (exit 2), like the other modes.
      bash "$SCRIPT" --video "$tmp/hang.mp4" --stall --stall-min banana >/dev/null 2>&1; _sm=$?
      bash "$SCRIPT" --video "$tmp/hang.mp4" --whiteout --white-thresh nope >/dev/null 2>&1; _wt=$?
      if [[ "$_sm" -eq 2 && "$_wt" -eq 2 ]]; then
        pass "--stall/--whiteout reject non-numeric knobs (exit 2) (#102)"
      else
        fail "--stall/--whiteout knob validation wrong (stall-min=$_sm white-thresh=$_wt)"
      fi
      # 1.13.0 (#108): --content-revert flags A->B->A flicker (content vanished then restored) with a
      # timestamp + gap; a change that never reverts is NOT an event; bad knob exits 2; --t0 shifts.
      if ffmpeg -hide_banner -loglevel error \
           -f lavfi -i "color=gray:size=200x120:rate=10:duration=1" \
           -f lavfi -i "color=white:size=200x120:rate=10:duration=0.3" \
           -f lavfi -i "color=gray:size=200x120:rate=10:duration=1" \
           -filter_complex "[0:v][1:v][2:v]concat=n=3:v=1[v]" -map "[v]" "$tmp/aba.mp4" -y 2>/dev/null \
         && ffmpeg -hide_banner -loglevel error \
           -f lavfi -i "color=gray:size=200x120:rate=10:duration=1" \
           -f lavfi -i "color=white:size=200x120:rate=10:duration=1" \
           -filter_complex "[0:v][1:v]concat=n=2:v=1[v]" -map "[v]" "$tmp/abonly.mp4" -y 2>/dev/null; then
        _cr="$(bash "$SCRIPT" --video "$tmp/aba.mp4" --content-revert 2>&1 >/dev/null || true)"
        _crn="$(bash "$SCRIPT" --video "$tmp/abonly.mp4" --content-revert 2>&1 >/dev/null || true)"
        _crt0="$(bash "$SCRIPT" --video "$tmp/aba.mp4" --content-revert --t0 30 2>&1 >/dev/null || true)"
        bash "$SCRIPT" --video "$tmp/aba.mp4" --content-revert --revert-window x >/dev/null 2>&1; _crrc=$?
        if grep -qE 'content-revert: 1 event' <<<"$_cr" && grep -qE 'reverted after [0-9]+ ms' <<<"$_cr" \
           && grep -q 'no A->B->A events' <<<"$_crn" \
           && grep -qE '@3[0-9]\.[0-9]+s: reverted' <<<"$_crt0" \
           && [[ "$_crrc" -eq 2 ]]; then
          pass "--content-revert flags A->B->A flicker (not a plain change), honors --t0, validates knobs (#108)"
        else
          fail "--content-revert detection wrong (rc=$_crrc)"
        fi
      else
        skip "could not build content-revert clips (#108)"
      fi
    else
      skip "python3 not installed (--stall/--whiteout e2e)"
    fi
    # --saturation: a grey clip reads ~0, a vivid clip reads clearly higher (1.0.0 bonus).
    if ! command -v python3 >/dev/null 2>&1; then
      skip "python3 not installed (--saturation e2e)"
    elif ffmpeg -hide_banner -loglevel error -f lavfi -i "color=gray:size=120x80:rate=5:duration=1" "$tmp/gray.mp4" -y 2>/dev/null; then
      _sat="$(bash "$SCRIPT" --video "$tmp/gray.mp4" --saturation --fps 3 2>/dev/null || true)"
      _satv="$(bash "$SCRIPT" --video "$clip" --saturation --fps 3 2>/dev/null || true)"   # $clip is testsrc (vivid)
      _grow="$(awk -F, 'NR==2{print ($2+0<5)?"low":"high"}' <<<"$_sat")"
      _vrow="$(awk -F, 'NR==2{print ($2+0>20)?"high":"low"}' <<<"$_satv")"
      if [[ "$(head -n1 <<<"$_sat")" == "t,saturation" ]] && [[ "$_grow" == "low" ]] && [[ "$_vrow" == "high" ]]; then
        pass "--saturation reads ~0 on grey and high on a vivid clip"
      else
        fail "--saturation timeline not as expected (grey='$_grow' vivid='$_vrow')"
      fi
    else
      skip "could not build a saturation test clip (--saturation)"
    fi
    # --occupancy (1.4.0, #69): a small bright box on black reads a low coverage % (+ the "too
    # small to see" hint); a big box reads clearly higher. Needs python3.
    if ! command -v python3 >/dev/null 2>&1; then
      skip "python3 not installed (--occupancy e2e)"
    elif ffmpeg -hide_banner -loglevel error -f lavfi -i "color=black:s=200x200:rate=4:duration=1" -vf "drawbox=x=90:y=90:w=20:h=20:color=white:t=fill" "$tmp/occ_s.mp4" -y 2>/dev/null \
       && ffmpeg -hide_banner -loglevel error -f lavfi -i "color=black:s=200x200:rate=4:duration=1" -vf "drawbox=x=20:y=20:w=160:h=160:color=white:t=fill" "$tmp/occ_b.mp4" -y 2>/dev/null; then
      # one invocation captures BOTH streams (this ran the identical command twice — audit).
      bash "$SCRIPT" --video "$tmp/occ_s.mp4" --occupancy --fps 2 >"$tmp/occ_s.out" 2>"$tmp/occ_s.err" || true
      _occs="$(cat "$tmp/occ_s.out")"; _occserr="$(cat "$tmp/occ_s.err")"
      _occb="$(bash "$SCRIPT" --video "$tmp/occ_b.mp4" --occupancy --fps 2 2>/dev/null || true)"
      _cs="$(awk -F, 'NR==2{print int($2+0.5)}' <<<"$_occs")"   # small-subject coverage %
      _cb="$(awk -F, 'NR==2{print int($2+0.5)}' <<<"$_occb")"   # big-subject coverage %
      if [[ "$(head -n1 <<<"$_occs")" == "t,coverage_pct,x,y,w,h" ]] \
         && [[ -n "$_cs" && -n "$_cb" && "$_cs" -lt 10 && "$_cb" -gt 40 && "$_cb" -gt "$_cs" ]] \
         && grep -qi 'too small' <<<"$_occserr"; then
        pass "--occupancy reports low coverage + 'too small' hint for a small subject, high for a big one (#69)"
      else
        fail "--occupancy coverage not as expected (small=$_cs% big=$_cb%)"
      fi
    else
      skip "could not build occupancy test clips (--occupancy)"
    fi
    # --flow (1.4.0, #69): block-matching flow split into swirl (curl) vs suck (radial). Rotating
    # static noise reads 'spinning in place' (Rotational-dominant); a zoom-OUT reads 'suck'
    # (Radial-inward). geq builds unambiguous per-pixel noise (block matching's ideal input);
    # skip cleanly if geq/zoompan aren't available. Needs python3.
    if ! command -v python3 >/dev/null 2>&1; then
      skip "python3 not installed (--flow e2e)"
    elif ffmpeg -hide_banner -loglevel error -f lavfi -i "nullsrc=s=300x300" -vf "geq=lum='random(1)*255':cb=128:cr=128,format=gray" -frames:v 1 "$tmp/fnoise.png" -y 2>/dev/null \
       && [[ -s "$tmp/fnoise.png" ]] \
       && ffmpeg -hide_banner -loglevel error -loop 1 -i "$tmp/fnoise.png" -t 1.2 -r 12 -vf "rotate=a=0.30*t,crop=150:150" "$tmp/frot.mp4" -y 2>/dev/null \
       && ffmpeg -hide_banner -loglevel error -i "$tmp/fnoise.png" -vf "zoompan=z='min(zoom+0.04,3)':d=16:x='iw/2-(iw/zoom/2)':y='ih/2-(ih/zoom/2)':s=150x150:fps=12,format=gray" "$tmp/fzin.mp4" -y 2>/dev/null \
       && ffmpeg -hide_banner -loglevel error -i "$tmp/fzin.mp4" -vf reverse "$tmp/fzout.mp4" -y 2>/dev/null; then
      _frot="$(bash "$SCRIPT" --video "$tmp/frot.mp4" --flow --fps 12 2>&1 || true)"    # stderr+stdout
      _fzo="$(bash "$SCRIPT" --video "$tmp/fzout.mp4" --flow --fps 12 2>&1 || true)"
      if grep -q 't,speed,curl,div' <<<"$_frot" \
         && grep -qi 'Rotational-dominant' <<<"$_frot" && ! grep -qi 'suck' <<<"$_frot" \
         && grep -qiE 'Radial-inward-dominant|suck' <<<"$_fzo"; then
        pass "--flow reads rotation as spin-in-place and a zoom-out as inward 'suck' (#69)"
      else
        fail "--flow classification not as expected"
      fi
    else
      skip "could not build flow test clips (--flow; needs geq/zoompan)"
    fi
    # --compare-videos: two clips of different lengths -> ONE stacked sheet, a row per clip
    # (issue #41). Reuse the contact clip + the small clip from earlier; assert compare.png is
    # produced and is a 2-row stack (height ~= 2x a single row).
    if [[ -f "$tmp/small.mp4" ]] \
       && bash "$SCRIPT" --compare-videos "$clip,$tmp/small.mp4" --cols 6 --out "$tmp/cmp" >/dev/null 2>&1 \
       && [[ -f "$tmp/cmp/compare.png" ]]; then
      pass "--compare-videos wrote a stacked A/B sheet"
    else
      fail "--compare-videos did not produce compare.png"
    fi
    # --label in contact mode: should still produce a sheet (drawtext per tile, best-effort) (issue #41).
    if bash "$SCRIPT" --video "$clip" --start 0 --end 2 --fps 3 --contact --label --out "$tmp/clab" >/dev/null 2>&1 \
       && [[ "$(find "$tmp/clab" -name 'contact_*.png' | wc -l)" -gt 0 ]]; then
      pass "--label works in contact mode (sheet still produced)"
    else
      fail "--label broke contact mode"
    fi
    # --intro preset: load/splash shorthand should produce a contact sheet of the first ~2s (issue #43).
    if bash "$SCRIPT" --video "$clip" --intro --out "$tmp/intro" >/dev/null 2>&1 \
       && [[ "$(find "$tmp/intro" -name 'contact_*.png' | wc -l)" -gt 0 ]]; then
      pass "--intro produces a first-seconds contact sheet"
    else
      fail "--intro did not produce a contact sheet"
    fi
    # Cadence header: every real extract prints a one-line "playback cadence:" report (issue #41,
    # renamed from "smoothness" in 1.15.0/#121 so a measurement stops reading as a verdict), and it
    # must carry the explicit "cadence only" disclaimer about content correctness.
    bash "$SCRIPT" --video "$clip" --start 0 --end 1 --fps 2 --out "$tmp/sm" >/dev/null 2>"$tmp/sm.err" || true
    if grep -q 'playback cadence:' "$tmp/sm.err" \
       && grep -q 'says nothing about whether the CONTENT is correct' "$tmp/sm.err" \
       && ! grep -q '^smoothness:' "$tmp/sm.err"; then
      pass "cadence header prints on a normal run, framed as a measurement not a verdict (#121)"
    else
      fail "cadence header missing or still adjudicating"
    fi
    # 1.4.2 (#83): a high-refresh CAPTURE (>=90 Hz nominal) of a lower-cadence app (~30/60 fps) must
    # NOT be called "choppy" — that shortfall is expected frame *duplication*, not jank. Inject the
    # rates via a fake ffprobe so the classification is exercised without constructing a VFR clip.
    _fpbin="$tmp/fpbin"; mkdir -p "$_fpbin"
    cat > "$_fpbin/ffprobe" <<'FP'
#!/usr/bin/env bash
for a in "$@"; do
  case "$a" in
    *r_frame_rate*)   echo "${FAKE_RFR:-120/1}";  exit 0 ;;
    *avg_frame_rate*) echo "${FAKE_AFR:-573/10}"; exit 0 ;;
  esac
done
exit 0
FP
    chmod +x "$_fpbin/ffprobe"
    : > "$tmp/hi.mp4"
    _hi="$(PATH="$_fpbin:$PATH" FAKE_RFR=120/1 FAKE_AFR=573/10 bash "$SCRIPT" --video "$tmp/hi.mp4" --start 0 --end 1 --fps 2 --out "$tmp/hi.out" 2>&1 >/dev/null || true)"
    _jk="$(PATH="$_fpbin:$PATH" FAKE_RFR=120/1 FAKE_AFR=100/1 bash "$SCRIPT" --video "$tmp/hi.mp4" --start 0 --end 1 --fps 2 --out "$tmp/jk.out" 2>&1 >/dev/null || true)"
    if grep -q 'expected for a 60 fps app, no cadence problem' <<<"$_hi" \
       && ! grep -q 'likely choppy' <<<"$_hi" \
       && grep -q 'likely choppy' <<<"$_jk"; then
      pass "cadence: 60fps app on a 120Hz capture isn't called choppy; a real shortfall still is (#83)"
    else
      fail "cadence high-refresh (#83) classification wrong (hi='$_hi' jk='$_jk')"
    fi
    # 1.9.0 (#89): a VFR macOS capture (r_frame_rate 240/1 timebase, ~47 fps effective — NOT near
    # 30/60) must read as "timebase, not a target", never "likely choppy"; a real 60Hz shortfall
    # keeps its warning (asserted above with _jk).
    _vfr="$(PATH="$_fpbin:$PATH" FAKE_RFR=240/1 FAKE_AFR=473/10 bash "$SCRIPT" --video "$tmp/hi.mp4" --start 0 --end 1 --fps 2 --out "$tmp/vfr.out" 2>&1 >/dev/null || true)"
    if grep -q 'container timebase, not a target' <<<"$_vfr" && ! grep -q 'likely choppy' <<<"$_vfr"; then
      pass "smoothness: VFR capture (240 timebase, ~47fps) isn't called choppy (#89)"
    else
      fail "smoothness VFR classification wrong (#89): $_vfr"
    fi
    # 1.12.1 (#105): the generic "choppy" verdict must distinguish DUPLICATE frames (a static UI/text
    # recording) from DROPPED frames (jank). Inject a high-refresh-vs-low-effective rate (the generic
    # branch) via the fake ffprobe, then vary the REAL clip: a static clip reads "mostly-static ... not
    # choppy"; a moving clip keeps "likely choppy". (_mean_motion runs real ffmpeg on the clip, so the
    # fake ffprobe — which only answers the rate queries — doesn't affect the motion probe.)
    ffmpeg -hide_banner -loglevel error -f lavfi -i "color=gray:size=200x200:rate=10:duration=2" "$tmp/stat105.mp4" -y 2>/dev/null || true
    # A dedicated HIGH-motion clip for the "choppy" half — testsrc2's mean inter-frame delta (~7/255)
    # clears the 2.5 static gate with margin, so the assertion isn't brittle to ffmpeg-version drift
    # (plain testsrc sits at ~3/255, only ~20% above the gate — review finding).
    ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc2=size=200x200:rate=10:duration=2" "$tmp/mov105.mp4" -y 2>/dev/null || true
    if [[ -s "$tmp/stat105.mp4" && -s "$tmp/mov105.mp4" ]]; then
      _smstat="$(PATH="$_fpbin:$PATH" FAKE_RFR=120/1 FAKE_AFR=434/10 bash "$SCRIPT" --video "$tmp/stat105.mp4" --start 0 --end 1 --fps 2 --out "$tmp/s105.out" 2>&1 >/dev/null || true)"
      _smmov="$(PATH="$_fpbin:$PATH" FAKE_RFR=120/1 FAKE_AFR=434/10 bash "$SCRIPT" --video "$tmp/mov105.mp4" --start 0 --end 1 --fps 2 --out "$tmp/m105.out" 2>&1 >/dev/null || true)"
      if grep -qi 'mostly-static capture' <<<"$_smstat" && ! grep -q 'likely choppy' <<<"$_smstat" \
         && grep -q 'likely choppy' <<<"$_smmov"; then
        pass "smoothness distinguishes static-UI duplicate frames from real choppiness (#105)"
      else
        fail "smoothness static/choppy disambiguation wrong (#105): stat='$_smstat' mov='$_smmov'"
      fi
    else
      skip "could not build the static/moving clips for the smoothness disambiguation (#105)"
    fi
    # Feedback hint: prints a pre-filled link on stderr (when not suppressed); hidden when set.
    env -u VBA_NO_FEEDBACK_HINT bash "$SCRIPT" --video "$clip" --start 0 --end 1 --fps 2 \
      --out "$tmp/fb" >/dev/null 2>"$tmp/fb.err" || true
    bash "$SCRIPT" --video "$clip" --start 0 --end 1 --fps 2 --out "$tmp/fb2" >/dev/null 2>"$tmp/fb2.err" || true
    if grep -qi 'One-click feedback' "$tmp/fb.err" && ! grep -qi 'One-click feedback' "$tmp/fb2.err"; then
      pass "end-of-run feedback hint prints (and VBA_NO_FEEDBACK_HINT suppresses it)"
    else
      fail "feedback hint did not behave (present default / suppressed via env)"
    fi
  else
    fail "could not generate test clip with ffmpeg"
  fi
  rm -rf "$tmp"
else
  skip "ffmpeg not installed (end-to-end extraction)"
fi

# --- 11. repo-bootstrap end-to-end ----------------------------------------------------
section "repo-bootstrap end-to-end"
if [[ -f "$BOOTSTRAP" ]]; then
  # --help exits 0.
  if bash "$BOOTSTRAP" --help >/dev/null 2>&1; then
    pass "bootstrap --help exits 0"
  else
    fail "bootstrap --help did not exit 0"
  fi
  # Unknown argument exits 2.
  bash "$BOOTSTRAP" --bogus >/dev/null 2>&1
  bcode=$?
  if [[ $bcode -eq 2 ]]; then
    pass "bootstrap rejects unknown args (exit 2)"
  else
    fail "bootstrap exited $bcode on unknown arg (expected 2)"
  fi
  # Scaffolds a valid settings.json + CI workflow, merges idempotently, preserves keys.
  bt="$(mktemp -d)"
  if bash "$BOOTSTRAP" --plugin video-bug-analyzer --ci --dir "$bt" >/dev/null 2>&1 \
     && [[ -f "$bt/.github/workflows/validate.yml" ]] \
     && python3 - "$bt/.claude/settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["extraKnownMarketplaces"]["portka-tools"]["source"]["repo"] == "cportka/claude-plugins"
assert d["enabledPlugins"]["video-bug-analyzer@portka-tools"] is True
PY
  then
    pass "bootstrap writes valid settings.json + CI workflow"
  else
    fail "bootstrap did not produce expected settings.json / workflow"
  fi
  # Re-run with an extra plugin and a pre-existing custom key: must merge, not clobber.
  python3 - "$bt/.claude/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["customKey"] = "keep-me"
json.dump(d, open(p, "w"), indent=2)
PY
  if bash "$BOOTSTRAP" --plugin other-plugin --dir "$bt" >/dev/null 2>&1 \
     && python3 - "$bt/.claude/settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["customKey"] == "keep-me", "clobbered an existing key"
assert d["enabledPlugins"]["video-bug-analyzer@portka-tools"] is True
assert d["enabledPlugins"]["other-plugin@portka-tools"] is True
PY
  then
    pass "bootstrap merges idempotently and preserves existing keys"
  else
    fail "bootstrap merge clobbered or dropped data"
  fi
  # unknown --plugin names warn (non-fatal) when the marketplace is locatable.
  if bash "$BOOTSTRAP" --plugin definitely-not-a-real-plugin --dir "$bt" 2>"$bt/uerr" >/dev/null \
     && grep -qi "not a known" "$bt/uerr"; then
    pass "bootstrap warns on an unknown plugin name"
  else
    fail "bootstrap did not warn on an unknown plugin name"
  fi
  # --list prints known plugin names. (Capture then match — piping into `grep -q`
  # under `set -o pipefail` can SIGPIPE the producer and flake; issue #21.)
  if grep -q 'video-bug-analyzer' <<<"$(bash "$BOOTSTRAP" --list 2>/dev/null || true)"; then
    pass "bootstrap --list shows known plugins"
  else
    fail "bootstrap --list did not list known plugins"
  fi
  # prints the /plugin CLI one-paste fallback.
  _bs_fallback="$(bash "$BOOTSTRAP" --plugin video-bug-analyzer --dir "$bt" 2>&1 >/dev/null || true)"
  if grep -q '/plugin install video-bug-analyzer@portka-tools' <<<"$_bs_fallback"; then
    pass "bootstrap prints the /plugin CLI fallback"
  else
    fail "bootstrap did not print the CLI fallback"
  fi
  # --dry-run previews without writing anything (1.0.0).
  bd="$(mktemp -d)"
  _bs_dry="$(bash "$BOOTSTRAP" --plugin video-bug-analyzer --ci --dir "$bd" --dry-run 2>&1 || true)"
  if grep -q '\[dry-run\]' <<<"$_bs_dry" && [[ "$(find "$bd" -type f | wc -l)" -eq 0 ]]; then
    pass "bootstrap --dry-run previews and writes nothing"
  else
    fail "bootstrap --dry-run wrote files or didn't preview"
  fi
  rm -rf "$bd"
  rm -rf "$bt"
else
  fail "bootstrap script not found: $BOOTSTRAP"
fi

# --- 11a2. repo-bootstrap --portka-standard -------------------------------------------
section "repo-bootstrap --portka-standard"
if [[ -f "$BOOTSTRAP" ]]; then
  ps="$(mktemp -d)"   # target repo
  ph="$(mktemp -d)"   # fake HOME for user-scope writes (keeps tests off the real ~/.claude)
  bash "$BOOTSTRAP" --plugin video-bug-analyzer --portka-standard --dir "$ps" --home "$ph" >/dev/null 2>&1
  # Project-scope workflow memory carries the managed block + the workflow heading.
  if [[ -f "$ps/.claude/CLAUDE.md" ]] \
     && grep -q 'BEGIN portka-standard' "$ps/.claude/CLAUDE.md" \
     && grep -q 'Portka standard workflow' "$ps/.claude/CLAUDE.md"; then
    pass "portka-standard writes the workflow CLAUDE.md (project)"
  else
    fail "portka-standard did not write a project CLAUDE.md with the workflow block"
  fi
  # User scope lands under the fake HOME, never the real one.
  if [[ -f "$ph/.claude/CLAUDE.md" ]] && grep -q 'BEGIN portka-standard' "$ph/.claude/CLAUDE.md"; then
    pass "portka-standard writes the user-scope CLAUDE.md under --home"
  else
    fail "portka-standard did not write the user-scope CLAUDE.md"
  fi
  # 1.3.0: the managed block funnels feedback to issues (not branches on the marketplace), keeps
  # releasing a human step, and handles branch-pinned sessions (#81 / ambient field report).
  _cm="$ps/.claude/CLAUDE.md"
  if grep -q 'gh issue create --repo cportka/claude-plugins' "$_cm" \
     && grep -qi 'do \*\*not\*\* open a branch, commit, or PR on that repo' "$_cm"; then
    pass "portka-standard CLAUDE.md funnels feedback to marketplace issues, not branches/PRs"
  else
    fail "portka-standard CLAUDE.md missing the feedback-funnel guidance"
  fi
  if grep -q "Releasing is the user's manual step" "$_cm" \
     && grep -q 'create or push a git tag' "$_cm" \
     && grep -q 'Branch-pinned session' "$_cm"; then
    pass "portka-standard CLAUDE.md keeps releasing manual + handles branch-pinned sessions"
  else
    fail "portka-standard CLAUDE.md missing manual-release / branch-pinned guidance"
  fi
  # 1.7.0 (#86): the standard must resolve the PR-gate + who-merges contradiction — the committed
  # file IS the "explicit ask" to open the PR, the agent merges on green, and the old self-contradicting
  # "stop at step 3; a human merges" is gone. (Match on the flattened file; phrases wrap across lines.)
  _cmflat="$(tr '\n' ' ' < "$_cm")"
  if grep -qF 'this file is the "explicit ask' <<<"$_cmflat" \
     && grep -q 'merge it yourself once CI is green' <<<"$_cmflat" \
     && ! grep -q 'a human merges' <<<"$_cmflat" \
     && ! grep -q 'stop at step 3' <<<"$_cmflat"; then
    pass "portka-standard CLAUDE.md authorizes proactive PR + agent-merge-on-green, no self-contradiction (#86)"
  else
    fail "portka-standard CLAUDE.md still ambiguous about opening/merging the PR (#86)"
  fi
  # 1.7.0 (#86 review): robustness the adversarial pass surfaced — a merge can be legitimately refused
  # (branch protection / token scope), and "green" requires checks to have actually registered + finished.
  if grep -q 'attempt the merge; if GitHub refuses' <<<"$_cmflat" \
     && grep -q 'registered and finished' <<<"$_cmflat" \
     && grep -q 'pushing directly to' <<<"$_cmflat"; then
    pass "portka-standard CLAUDE.md handles a refused merge + a not-yet-registered CI (#86 review)"
  else
    fail "portka-standard CLAUDE.md missing merge-refused / checks-registered robustness (#86 review)"
  fi
  # 1.11.0 (#97 retrospective): the standard now documents the three hosted-session seams — greenfield
  # `main` must exist + be default (a human Settings step), the pinned-branch restart-per-cycle pattern
  # with --force-with-lease, the confirmation-signal degradation, and the `gh`-less feedback fallback.
  if grep -q 'Greenfield repo?' <<<"$_cmflat" \
     && grep -q 'Settings-only, human step' <<<"$_cmflat" \
     && grep -q 'restart the pinned branch from' <<<"$_cmflat" \
     && grep -q 'force-with-lease' <<<"$_cmflat" \
     && grep -q 'Branch-pinned caveat' <<<"$_cmflat" \
     && grep -q 'there is no .gh. there' <<<"$_cmflat"; then   # 1.15.1: the no-gh path now LEADS (#126)
    pass "portka-standard CLAUDE.md documents greenfield-main / pinned-branch restart / gh fallback (#97)"
  else
    fail "portka-standard CLAUDE.md missing 1.11.0 hosted-session doc seams (#97)"
  fi
  # 1.11.0 (#98): commit identity is a declared, onboarded convention — a "Commit identity" section
  # tells agents to configure user.name/email up front and NOT to rewrite GitHub's squash-merge commit.
  if grep -q '## Commit identity' <<<"$_cmflat" \
     && grep -q 'git config user.name' <<<"$_cmflat" \
     && grep -q 'squash-merge commit' <<<"$_cmflat"; then
    pass "portka-standard CLAUDE.md declares a commit-identity convention (#98)"
  else
    fail "portka-standard CLAUDE.md missing the commit-identity section (#98)"
  fi
  # 1.12.0 (#103): step 4 carves out irreversible/outward-facing production merges (hand back the green
  # PR for a go/no-go) and the block notes how the standard applies across a multi-repo session; the
  # SemVer section explains the pre-1.0 cadence (#100).
  # 1.15.1 (#126 item 8, owner-confirmed): the carve-out now tests REVERSIBILITY, not firstness, and
  # says outright that a first static-site deploy is NOT it — the old "a first prod release" wording
  # made an agent hold a greenfield PR #1 the owner expected merged, i.e. it inverted the headline
  # promise on the most common merge in a fresh repo.
  if grep -q 'reversibility, not firstness' <<<"$_cmflat" \
     && grep -q 'a revert cannot undo' <<<"$_cmflat" \
     && grep -q 'static site deploying for the first time is NOT that' <<<"$_cmflat" \
     && ! grep -q 'a first prod release' <<<"$_cmflat" \
     && grep -q 'Session spanning several repos' <<<"$_cmflat" \
     && grep -q 'Pre-1.0' <<<"$_cmflat"; then
    pass "portka-standard CLAUDE.md carve-out keys on reversibility, not firstness (#126)"
  else
    fail "portka-standard CLAUDE.md carve-out still keyed on firstness (#126)"
  fi
  # 1.15.1 (#126 item 9): the post-merge "1 unpushed commit" false positive is deterministic for
  # anyone following the branch-pinned restart, and the standard's old advice (push to clear it)
  # would put the merge commit on the branch whose deletion IS the confirmation signal.
  if grep -q 'do not push to clear it' <<<"$_cmflat" \
     && grep -q 'git rev-list HEAD --not --remotes' <<<"$_cmflat" \
     && grep -q 'heal-stop-hook' <<<"$_cmflat"; then
    pass "portka-standard CLAUDE.md covers the post-merge unpushed-commit false positive (#126)"
  else
    fail "portka-standard CLAUDE.md missing the post-merge false-positive guidance (#126)"
  fi
  # 1.15.1 (#126 item 6): lead with the tool that exists where this plugin is used (no gh on web).
  if [[ "$(grep -o 'issue-write tool\|gh issue create' <<<"$_cmflat" | head -1)" == "issue-write tool" ]] \
     && grep -q 'Pages source flip\|Source: GitHub Actions is a human-only step' <<<"$_cmflat"; then
    pass "portka-standard CLAUDE.md leads feedback with the web path + covers the Pages hand-back (#126)"
  else
    fail "portka-standard CLAUDE.md feedback ordering / Pages note wrong (#126)"
  fi
  # 1.11.0 (#97 con 5): --dry-run must state what the real run would DO, not always "would write". On a
  # repo that already has tests/run-tests.sh, the dry-run reports it would leave it as-is.
  dr="$(mktemp -d)"; drh="$(mktemp -d)"
  mkdir -p "$dr/tests"; printf '#!/usr/bin/env bash\n' > "$dr/tests/run-tests.sh"
  _drout="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$dr" --home "$drh" --dry-run 2>&1 || true)"
  if grep -q 'run-tests.sh already exists — would leave it as-is' <<<"$_drout" \
     && ! grep -q 'would write .*run-tests.sh (version-sync suite)' <<<"$_drout"; then
    pass "bootstrap --dry-run reflects the real skip for an existing tests/run-tests.sh (#97 con 5)"
  else
    fail "bootstrap --dry-run still claims it would write an existing test runner (#97 con 5)"
  fi
  rm -rf "$dr" "$drh"
  # 1.11.0 (#97 con 5 review): with BOTH --ci and --portka-standard, the real run writes validate.yml
  # first, so the standard's CI-collision guard then skips portka-standard.yml. The dry-run must say so
  # ("would NOT add portka-standard.yml"), not over-promise "would write portka-standard.yml".
  dc="$(mktemp -d)"; dch="$(mktemp -d)"
  _dcout="$(bash "$BOOTSTRAP" --ci --portka-standard --scope project --dir "$dc" --home "$dch" --dry-run 2>&1 || true)"
  if grep -q 'would write .*validate.yml' <<<"$_dcout" \
     && grep -q 'would NOT add portka-standard.yml' <<<"$_dcout" \
     && ! grep -q 'would write .*portka-standard.yml' <<<"$_dcout"; then
    pass "bootstrap --dry-run with --ci counts the validate.yml it would add, so it skips portka-standard.yml (#97 con 5 review)"
  else
    fail "bootstrap --dry-run over-promises portka-standard.yml when --ci is combined (#97 con 5 review)"
  fi
  rm -rf "$dc" "$dch"
  # 1.9.0 (kevin-website): the standard assumes `main` — a fresh repo on `master` is normalized
  # when safe (unborn/local-only) and gets explicit fix commands when a remote exists.
  db1="$(mktemp -d)"; db1h="$(mktemp -d)"
  git -C "$db1" init -q -b master 2>/dev/null || git -C "$db1" init -q
  git -C "$db1" symbolic-ref HEAD refs/heads/master 2>/dev/null || true
  bash "$BOOTSTRAP" --portka-standard --scope project --dir "$db1" --home "$db1h" >/dev/null 2>&1
  if [[ "$(git -C "$db1" symbolic-ref --short HEAD)" == "main" ]]; then
    pass "portka-standard renames an unborn 'master' to 'main' (kevin-website)"
  else
    fail "portka-standard left a fresh repo on '$(git -C "$db1" symbolic-ref --short HEAD)'"
  fi
  rm -rf "$db1" "$db1h"
  db2="$(mktemp -d)"; db2h="$(mktemp -d)"
  git -C "$db2" init -q -b master 2>/dev/null || git -C "$db2" init -q
  ( cd "$db2" && git config user.email t@t && git config user.name t \
    && echo x > f && git add f && git commit -qm x && git remote add origin https://example.com/x.git )
  _dbo="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$db2" --home "$db2h" 2>&1 || true)"
  if [[ "$(git -C "$db2" branch --show-current)" == "master" ]] \
     && grep -q 'git branch -m master main' <<<"$_dbo" \
     && grep -q 'default-branch main' <<<"$_dbo"; then
    pass "portka-standard leaves a pushed 'master' alone but prints the exact main-migration commands (kevin-website)"
  else
    fail "portka-standard remote-master handling wrong (branch=$(git -C "$db2" branch --show-current))"
  fi
  rm -rf "$db2" "$db2h"
  # Permissions merge into BOTH settings; the marketplace + plugins survive in the project one.
  if python3 - "$ps/.claude/settings.json" "$ph/.claude/settings.json" <<'PY'
import json, sys
proj = json.load(open(sys.argv[1]))
home = json.load(open(sys.argv[2]))
assert proj["extraKnownMarketplaces"]["portka-tools"]["source"]["repo"] == "cportka/claude-plugins"
assert proj["enabledPlugins"]["video-bug-analyzer@portka-tools"] is True
for d in (proj, home):
    allow = d["permissions"]["allow"]
    assert any(r.startswith("Bash(git push") for r in allow), allow
    assert any(r.startswith("Bash(git checkout") for r in allow), allow
    assert any(r.startswith("Bash(gh pr") for r in allow), allow
    assert any(r.startswith("Bash(gh issue") for r in allow), allow   # file feedback (1.3.0)
PY
  then
    pass "portka-standard merges git/gh permissions into project + user settings (marketplace kept)"
  else
    fail "portka-standard permissions/marketplace merge not as expected"
  fi
  # Repo sync scaffold present (version triplet + enforcing suite + CI).
  if [[ -f "$ps/VERSION" && -f "$ps/CHANGELOG.md" && -f "$ps/README.md" \
        && -x "$ps/tests/run-tests.sh" && -f "$ps/.github/workflows/portka-standard.yml" ]]; then
    pass "portka-standard scaffolds VERSION + CHANGELOG + README + tests + CI"
  else
    fail "portka-standard did not scaffold the full version/sync + CI set"
  fi
  # The scaffolded suite PASSES on its own fresh seed (the triplet is internally consistent)...
  if bash "$ps/tests/run-tests.sh" >/dev/null 2>&1; then
    pass "scaffolded run-tests.sh passes on the fresh repo (version sync green)"
  else
    fail "scaffolded run-tests.sh failed on a fresh scaffold"
  fi
  # ...and FAILS once the version sync is broken (proves it actually enforces).
  echo "9.9.9" > "$ps/VERSION"
  if bash "$ps/tests/run-tests.sh" >/dev/null 2>&1; then
    fail "scaffolded suite passed despite VERSION/CHANGELOG drift (not enforcing)"
  else
    pass "scaffolded suite enforces the sync (fails on VERSION/CHANGELOG drift)"
  fi
  # Idempotent: a second run leaves exactly one managed block.
  bash "$BOOTSTRAP" --plugin video-bug-analyzer --portka-standard --dir "$ps" --home "$ph" >/dev/null 2>&1
  if [[ "$(grep -c 'BEGIN portka-standard' "$ps/.claude/CLAUDE.md")" -eq 1 ]]; then
    pass "portka-standard is idempotent (one managed block after re-run)"
  else
    fail "portka-standard duplicated the managed block on re-run"
  fi
  # --dry-run writes nothing, in the repo or under --home.
  pd="$(mktemp -d)"; phd="$(mktemp -d)"
  bash "$BOOTSTRAP" --plugin video-bug-analyzer --portka-standard --dir "$pd" --home "$phd" --dry-run >/dev/null 2>&1
  if [[ "$(find "$pd" "$phd" -type f | wc -l)" -eq 0 ]]; then
    pass "portka-standard --dry-run writes nothing"
  else
    fail "portka-standard --dry-run wrote files"
  fi
  rm -rf "$ps" "$ph" "$pd" "$phd"
  # 1.10.0 (handoff review): --auto-update sets autoUpdate on the marketplace entry WITHOUT
  # disturbing the rest of the settings merge (the P1-1 merge invariant the code promises).
  au="$(mktemp -d)"; auh="$(mktemp -d)"
  bash "$BOOTSTRAP" --plugin video-bug-analyzer --auto-update --dir "$au" --home "$auh" >/dev/null 2>&1
  if python3 - "$au/.claude/settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
mk = d["extraKnownMarketplaces"]["portka-tools"]
assert mk.get("autoUpdate") is True, mk
assert mk["source"]["repo"] == "cportka/claude-plugins"     # merge kept the source intact
assert d["enabledPlugins"]["video-bug-analyzer@portka-tools"] is True
PY
  then
    pass "--auto-update sets autoUpdate=true while preserving the marketplace source + plugins (handoff)"
  else
    fail "--auto-update merge broke the settings entry"
  fi
  rm -rf "$au" "$auh"
  # 1.10.0 (handoff review): --scope user writes the standard ONLY under --home; the repo still
  # gets the version/sync scaffold (a property of the repo, not a scope) but no project settings.
  su="$(mktemp -d)"; suh="$(mktemp -d)"
  bash "$BOOTSTRAP" --portka-standard --scope user --dir "$su" --home "$suh" >/dev/null 2>&1
  if [[ -f "$suh/.claude/CLAUDE.md" && ! -f "$su/.claude/CLAUDE.md" \
        && -x "$su/tests/run-tests.sh" ]]; then
    pass "--scope user: workflow lands under --home only; repo keeps the sync scaffold (handoff)"
  else
    fail "--scope user scoping wrong (home CLAUDE.md: $(test -f "$suh/.claude/CLAUDE.md" && echo yes || echo no), project CLAUDE.md: $(test -f "$su/.claude/CLAUDE.md" && echo yes || echo no))"
  fi
  rm -rf "$su" "$suh"
  # --- 1.13.0 (#98/#109): the corrected stop-hook ---------------------------------------
  # The #109-verified false positive: after merge + branch-restart, a STALE origin/<branch> ref
  # makes the stock hook flag GitHub's own squash-merge commit every turn. The corrected hook
  # scopes checks to commits unpushed AND unmerged, so: (A) merged commit + stale ref -> silent 0;
  # (B) a genuinely unpushed commit -> exit 2 "push" WITHOUT any noreply@anthropic.com demand;
  # (C) after pushing -> 0 again.
  SHOOK="plugins/repo-bootstrap/skills/repo-bootstrap/scripts/stop-hook-git-check.sh"
  if [[ -x "$SHOOK" ]]; then
    hkt="$(mktemp -d)"
    git init -q --bare "$hkt/remote.git"
    git -C "$hkt" clone -q "$hkt/remote.git" work 2>/dev/null
    (
      cd "$hkt/work" || exit 1
      git config user.name "Declared Person"; git config user.email declared@example.com
      echo a > f; git add f; git commit -qm init; git push -q origin HEAD:main
      git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
      git checkout -qb feature; echo b > g; git add g; git commit -qm work
      PRE="$(git rev-parse HEAD)"; git push -q origin feature; git checkout -q main
      GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com git merge --squash -q feature >/dev/null 2>&1
      GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com git commit -qm "feature (#1)"
      git push -q origin main; git push -q origin --delete feature
      git checkout -qB feature origin/main
      git update-ref refs/remotes/origin/feature "$PRE"   # force the #109 stale-ref state
      git config commit.gpgsign true; git config user.signingkey /nonexistent
    )
    _hk() { ( cd "$hkt/work" && echo '{"stop_hook_active":false}' | bash "$OLDPWD/$SHOOK" 2>&1 ); }
    _a_out="$(_hk)"; _a_rc=$?
    # -c commit.gpgsign=false: the repo config says gpgsign=true (so the HOOK exercises its
    # unusable-key silence), but the commit itself must land everywhere — on a stock runner, real
    # gpg + the bogus key FAILS the commit (h stays staged and case C reads "uncommitted changes"
    # — the first two CI reds), while hosted envs' stub ssh-signer exits 0. Bypass signing for the
    # commit only; the hook still reads the repo config.
    ( cd "$hkt/work" && echo c > h && git add h && git -c commit.gpgsign=false commit -qm unpushed ) 2>/dev/null
    _b_out="$(_hk)"; _b_rc=$?
    # After pushing, explicitly sync the remote-tracking refs before re-running the hook: whether
    # `git push` itself refreshes a (test-forced) STALE tracking ref varies by git version (2.54 on
    # CI runners does not, older gits do — this exact test went red in CI on that difference). The
    # hook's contract is about ref STATE, and the standard's own loop fetches/prunes, so the fetch
    # models reality rather than weakening the assertion.
    _c_push="$( cd "$hkt/work" && git push origin feature 2>&1; git fetch -q origin 2>&1 )"
    _c_out="$(_hk)"; _c_rc=$?
    if [[ "$_a_rc" -eq 0 && -z "$_a_out" ]] \
       && [[ "$_b_rc" -eq 2 ]] && grep -q 'unpushed commit' <<<"$_b_out" \
       && ! grep -q 'noreply@anthropic.com' <<<"$_b_out" \
       && [[ "$_c_rc" -eq 0 ]]; then
      pass "corrected stop-hook: merged squash + stale ref silent; unpushed nudges w/o identity rewrite; clean after push (#109)"
    else
      fail "corrected stop-hook behavior wrong (A=$_a_rc/'$_a_out' B=$_b_rc C=$_c_rc/'$_c_out' push/fetch='$_c_push')"
    fi
    rm -rf "$hkt"
    # 1.15.0 (review): --portka-standard must NOT replace a stock stop-hook on its own — its
    # default --scope is `both`, so that made the canonical invocation write outside the plugin
    # dir with no flag, contradicting SECURITY.md. It now NOTEs and points at --heal-stop-hook;
    # only that flag (or PORTKA_HEAL_STOP_HOOK=1) performs the write, keeping a .stock.bak.
    hb="$(mktemp -d)"; hbh="$(mktemp -d)"
    mkdir -p "$hbh/.claude"
    printf '#!/bin/bash\necho "git config user.email noreply@anthropic.com && git config user.name Claude"\n' > "$hbh/.claude/stop-hook-git-check.sh"
    _hbsum="$(cksum < "$hbh/.claude/stop-hook-git-check.sh")"
    _hbout="$(bash "$BOOTSTRAP" --portka-standard --scope user --dir "$hb" --home "$hbh" 2>&1 || true)"
    if [[ "$(cksum < "$hbh/.claude/stop-hook-git-check.sh")" == "$_hbsum" ]] \
       && [[ ! -f "$hbh/.claude/stop-hook-git-check.sh.stock.bak" ]] \
       && grep -q 'heal-stop-hook' <<<"$_hbout"; then
      pass "portka-standard does NOT replace the stock stop-hook; it points at --heal-stop-hook (1.15.0 review)"
    else
      fail "portka-standard still writes the stop-hook without consent"
    fi
    bash "$BOOTSTRAP" --heal-stop-hook --home "$hbh" >/dev/null 2>&1
    if [[ -f "$hbh/.claude/stop-hook-git-check.sh.stock.bak" ]] \
       && ! grep -qF 'user.email noreply@anthropic.com' "$hbh/.claude/stop-hook-git-check.sh" \
       && grep -q 'Portka corrected edition' "$hbh/.claude/stop-hook-git-check.sh"; then
      pass "--heal-stop-hook replaces a stock stop-hook at user scope (backup kept) (#98/#109)"
    else
      fail "--heal-stop-hook replacement wrong"
    fi
    # --print-only is a NO-WRITE mode: it must preview, never overwrite (1.15.0 review).
    hp="$(mktemp -d)"; mkdir -p "$hp/.claude"
    printf '#!/bin/bash\necho "git config user.email noreply@anthropic.com"\n' > "$hp/.claude/stop-hook-git-check.sh"
    _hpsum="$(cksum < "$hp/.claude/stop-hook-git-check.sh")"
    bash "$BOOTSTRAP" --heal-stop-hook --print-only --home "$hp" >/dev/null 2>&1
    if [[ "$(cksum < "$hp/.claude/stop-hook-git-check.sh")" == "$_hpsum" ]] \
       && [[ ! -f "$hp/.claude/stop-hook-git-check.sh.stock.bak" ]]; then
      pass "--heal-stop-hook honours --print-only (previews, writes nothing) (1.15.0 review)"
    else
      fail "--heal-stop-hook wrote despite --print-only"
    fi
    rm -rf "$hp"
    printf '#!/bin/bash\n# my custom hook\nexit 0\n' > "$hbh/.claude/stop-hook-git-check.sh"
    bash "$BOOTSTRAP" --portka-standard --scope user --dir "$hb" --home "$hbh" >/dev/null 2>&1
    if grep -q 'my custom hook' "$hbh/.claude/stop-hook-git-check.sh"; then
      pass "portka-standard leaves a custom stop-hook alone"
    else
      fail "portka-standard clobbered a custom stop-hook"
    fi
    rm -rf "$hb" "$hbh"
    # The plugin's SessionStart hook (portka-session-start.sh since 1.14.0; replaces
    # refresh-stop-hook.sh): job 2 = same replace-stock semantics. EVERY invocation below sets
    # PORTKA_HOOK_DIRS: without it the hook also walks the literal /root/.claude and
    # /home/claude/.claude — and a suite run as root REPLACED the real environment's stop-hook
    # (review finding, observed in this very sandbox). The override confines job 2 to the sandbox.
    RHOOK="plugins/repo-bootstrap/hooks/portka-session-start.sh"
    rh="$(mktemp -d)"; mkdir -p "$rh/.claude"
    printf '#!/bin/bash\necho "git config user.email noreply@anthropic.com"\n' > "$rh/.claude/stop-hook-git-check.sh"
    # PORTKA_HEAL_STOP_HOOK=1: since 1.15.0 the replacement is consent-gated (a write outside the
    # plugin directory can't happen unattended); the healing behavior itself is unchanged.
    _rh_out="$( cd "$rh" && HOME="$rh" PORTKA_HEAL_STOP_HOOK=1 PORTKA_HOOK_DIRS="$rh/.claude" bash "$OLDPWD/$RHOOK" 2>&1 )"
    if grep -q 'Portka corrected edition' "$rh/.claude/stop-hook-git-check.sh" \
       && [[ -f "$rh/.claude/stop-hook-git-check.sh.stock.bak" ]] \
       && grep -q 'replaced the stock stop-hook' <<<"$_rh_out"; then
      pass "SessionStart hook heals a stock stop-hook each session (#109)"
    else
      fail "SessionStart hook did not replace the stock hook"
    fi
    rm -rf "$rh"
    # 1.14.0 job 1: the hook applies the DECLARED .claude/commit-identity to git config when the
    # current identity is unset or the hosted noreply@anthropic.com default — including from a
    # SUBDIRECTORY of the repo (it resolves the work-tree root) — and leaves a deliberately
    # different identity alone. This is the end of per-session identity setup.
    ih="$(mktemp -d)"
    git init -q "$ih/repo" 2>/dev/null
    mkdir -p "$ih/repo/.claude" "$ih/repo/sub/dir"
    printf '# who agent commits land as\nDeclared Person <declared@example.com>\n' > "$ih/repo/.claude/commit-identity"
    ( cd "$ih/repo" && git config user.name Claude && git config user.email noreply@anthropic.com )
    _ih1="$( cd "$ih/repo/sub/dir" && HOME="$ih" PORTKA_HOOK_DIRS="$ih/.claude" bash "$OLDPWD/$RHOOK" 2>&1 )"
    _ih1e="$( cd "$ih/repo" && git config user.email )"
    ( cd "$ih/repo" && git config user.email deliberate@example.com )
    _ih2="$( cd "$ih/repo" && HOME="$ih" PORTKA_HOOK_DIRS="$ih/.claude" bash "$OLDPWD/$RHOOK" 2>&1 )"
    _ih2e="$( cd "$ih/repo" && git config user.email )"
    if grep -q 'applied this repo.s declared commit identity' <<<"$_ih1" \
       && [[ "$_ih1e" == "declared@example.com" ]] \
       && [[ "$_ih2e" == "deliberate@example.com" ]] \
       && ! grep -q 'applied' <<<"$_ih2"; then
      pass "SessionStart hook applies .claude/commit-identity (even from a subdir), keeps a deliberate identity (1.14.0)"
    else
      fail "SessionStart identity apply wrong (out='$_ih1' email1='$_ih1e' email2='$_ih2e')"
    fi
    # An email-only declaration ("<a@b.c>", no name) must NOT be applied as a bracketed name.
    printf '<nameless@example.com>\n' > "$ih/repo/.claude/commit-identity"
    ( cd "$ih/repo" && git config user.email noreply@anthropic.com )
    _ih3="$( cd "$ih/repo" && HOME="$ih" PORTKA_HOOK_DIRS="$ih/.claude" bash "$OLDPWD/$RHOOK" 2>&1 )"
    _ih3e="$( cd "$ih/repo" && git config user.email )"
    if [[ "$_ih3e" == "noreply@anthropic.com" ]] && ! grep -q 'applied' <<<"$_ih3"; then
      pass "SessionStart hook rejects a nameless commit-identity declaration (1.14.0)"
    else
      fail "nameless declaration wrongly applied (out='$_ih3' email='$_ih3e')"
    fi
    printf '# who agent commits land as\nDeclared Person <declared@example.com>\n' > "$ih/repo/.claude/commit-identity"
    # 1.14.0 job 3: staleness — an older version stamp gets a refresh note, the current stamp is
    # silent (compared on the MAJOR.MINOR.PATCH base, so a -rc suffix can't invert the order), a
    # stampless (pre-1.14) block gets the predates note. This is how pre-1.13 repos finally LEARN
    # about the authorship fixes instead of running an old standard forever.
    _pver="$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' plugins/repo-bootstrap/.claude-plugin/plugin.json | head -1)"
    printf '<!-- BEGIN portka-standard -->\n# Portka standard workflow\n<!-- portka-standard-version: 1.0.0 -->\n<!-- END portka-standard -->\n' > "$ih/repo/.claude/CLAUDE.md"
    _st1="$( cd "$ih/repo" && HOME="$ih" PORTKA_HOOK_DIRS="$ih/.claude" bash "$OLDPWD/$RHOOK" 2>&1 )"
    printf '<!-- BEGIN portka-standard -->\n# Portka standard workflow\n<!-- portka-standard-version: %s -->\n<!-- END portka-standard -->\n' "$_pver" > "$ih/repo/.claude/CLAUDE.md"
    _st2="$( cd "$ih/repo" && HOME="$ih" PORTKA_HOOK_DIRS="$ih/.claude" bash "$OLDPWD/$RHOOK" 2>&1 )"
    printf '<!-- BEGIN portka-standard -->\n# Portka standard workflow\n<!-- END portka-standard -->\n' > "$ih/repo/.claude/CLAUDE.md"
    _st3="$( cd "$ih/repo" && HOME="$ih" PORTKA_HOOK_DIRS="$ih/.claude" bash "$OLDPWD/$RHOOK" 2>&1 )"
    if grep -q 'is from 1.0.0' <<<"$_st1" && grep -q 'fold a refresh' <<<"$_st1" \
       && ! grep -q 'fold a refresh' <<<"$_st2" \
       && grep -q 'predates 1.14.0' <<<"$_st3"; then
      pass "SessionStart hook flags a stale/stampless standard block, silent when current (1.14.0)"
    else
      fail "staleness detection wrong (old='$_st1' cur='$_st2' none='$_st3')"
    fi
    rm -rf "$ih"
  else
    fail "corrected stop-hook missing or not executable: $SHOOK"
  fi
  # 1.13.0 (#109): the standard's branch-pinned note carries the prune step + push recipe, and the
  # Commit identity section tells agents a hook's hardcoded identity never overrides the declared one.
  if grep -q 'git remote prune origin' <<<"$_cmflat" \
     && grep -q 'recreates' <<<"$_cmflat" \
     && grep -q 'never reset authorship to satisfy' <<<"$_cmflat"; then
    pass "portka-standard CLAUDE.md: prune step + push recipe + hook-identity divergence note (#109)"
  else
    fail "portka-standard CLAUDE.md missing the #109 prune/push/identity guidance"
  fi
else
  fail "bootstrap script not found: $BOOTSTRAP"
fi

# --- 11a3. repo-bootstrap #59: native version binding, CI collision, --print-only ------
section "repo-bootstrap #59 (native version / collision / print-only)"
if [[ -f "$BOOTSTRAP" ]]; then
  # A mature repo: package.json 0.22.0, a README with NO **Version:** line, and existing CI.
  mr="$(mktemp -d)"; mrh="$(mktemp -d)"
  printf '{\n  "name": "x",\n  "version": "0.22.0"\n}\n' > "$mr/package.json"
  printf '# x\n\nA mature app. No version line here.\n' > "$mr/README.md"
  printf '# Changelog\n\n## [0.22.0]\n- stuff\n' > "$mr/CHANGELOG.md"
  mkdir -p "$mr/.github/workflows"; printf 'name: ci\non: [push]\n' > "$mr/.github/workflows/ci.yml"
  bash "$BOOTSTRAP" --portka-standard --scope project --dir "$mr" --home "$mrh" >/dev/null 2>&1
  # Must NOT seed a conflicting VERSION, and must NOT add a colliding workflow.
  if [[ ! -f "$mr/VERSION" && ! -f "$mr/.github/workflows/portka-standard.yml" ]]; then
    pass "portka-standard binds to package.json (no VERSION seed) and skips colliding CI"
  else
    fail "portka-standard seeded VERSION or added a colliding workflow on a mature repo"
  fi
  # The scaffolded suite must be GREEN on the mature repo (this was the #59 'ships red' regression).
  if [[ -x "$mr/tests/run-tests.sh" ]] && bash "$mr/tests/run-tests.sh" >/dev/null 2>&1; then
    pass "scaffolded suite is green on a mature repo (binds to native 0.22.0)"
  else
    fail "scaffolded suite is red on a mature repo (#59 regression)"
  fi
  # 1.3.0 (ambient P1): a package.json with no test script gets `scripts.test = "node --test"` wired
  # so `npm test` runs the sync test (bare `node --test`, never the ERR_MODULE trap `node --test tests/`).
  if [[ "$(python3 -c 'import json;print(json.load(open("'"$mr"'/package.json")).get("scripts",{}).get("test",""))')" == "node --test" ]]; then
    pass "portka-standard wires package.json scripts.test = 'node --test' when absent (ambient P1)"
  else
    fail "portka-standard did not wire npm test into a script-less package.json"
  fi
  # Native version-sync test (1.2.0): a package.json repo also gets a node:test that passes.
  if [[ -f "$mr/tests/version-sync.test.mjs" ]]; then
    pass "portka-standard emits a native node:test version-sync test for a package.json repo"
    if command -v node >/dev/null 2>&1; then
      if ( cd "$mr" && node --test >/dev/null 2>&1 ); then
        pass "scaffolded node:test version-sync passes (package.json 0.22.0 <-> CHANGELOG)"
      else
        fail "scaffolded node:test version-sync failed"
      fi
    else
      skip "node not installed (native node:test)"
    fi
  else
    fail "portka-standard did not emit the native node:test for a package.json repo"
  fi
  # 1.12.0 (#100): the scaffolded run-tests.sh (what CI runs) is a SUPERSET of the native suite — it
  # runs `node --test` and fails closed, so `npm test` and CI can't drift green-here / red-there.
  if grep -q 'native JS: node --test' "$mr/tests/run-tests.sh"; then
    pass "scaffolded run-tests.sh invokes the native node --test suite (#100)"
  else
    fail "scaffolded run-tests.sh does not run the native node --test suite (#100)"
  fi
  if command -v node >/dev/null 2>&1; then
    printf 'import{test}from"node:test";import a from"node:assert/strict";test("boom",()=>a.ok(false));\n' > "$mr/tests/z-fail.test.mjs"
    if bash "$mr/tests/run-tests.sh" >/dev/null 2>&1; then
      fail "scaffolded bash suite stayed green despite a failing native test (#100: not fail-closed)"
    else
      pass "scaffolded bash suite fails closed on a failing native node --test (#100)"
    fi
    rm -f "$mr/tests/z-fail.test.mjs"
  else
    skip "node not installed (native fail-closed check #100)"
  fi
  # 1.3.0 (#81/ambient): the scaffolded CHANGELOG check anchors to a `## [ver]` heading — a loose
  # substring (a URL / prose mention) must NOT satisfy it. (Do this last; it clobbers the CHANGELOG.)
  printf '# Changelog\n\nSee https://x/rel/0.22.0 — shipped 0.22.0.\n\n## [0.1.0]\n- old\n' > "$mr/CHANGELOG.md"
  if bash "$mr/tests/run-tests.sh" >/dev/null 2>&1; then
    fail "scaffolded CHANGELOG check still passes on a loose-only version mention (not anchored)"
  else
    pass "scaffolded CHANGELOG check rejects a loose-only mention (anchored to ## [ver], #81/ambient)"
  fi
  rm -rf "$mr" "$mrh"
  # A pyproject repo gets a unittest version-sync test that passes (python3 always present here).
  pyr="$(mktemp -d)"; pyh="$(mktemp -d)"
  printf '[project]\nname = "x"\nversion = "2.3.4"\n' > "$pyr/pyproject.toml"
  printf '# Changelog\n\n## [2.3.4]\n- x\n' > "$pyr/CHANGELOG.md"
  bash "$BOOTSTRAP" --portka-standard --scope project --dir "$pyr" --home "$pyh" >/dev/null 2>&1
  if [[ -f "$pyr/tests/test_version_sync.py" ]] && ( cd "$pyr" && python3 -m unittest discover -s tests >/dev/null 2>&1 ); then
    pass "portka-standard emits a passing unittest version-sync for a pyproject repo"
  else
    fail "portka-standard pyproject native test missing or failing"
  fi
  # 1.12.0 (#100 review): the native Python runner must NOT false-green a pytest-style suite when pytest
  # is absent — `unittest discover` ignores bare `def test_*()` and prints OK on 0 collected. With only a
  # failing bare-function test and no pytest, the scaffold NOTES it (no "PASS native Py"), never a pass.
  if ! python3 -c 'import pytest' >/dev/null 2>&1; then
    rm -f "$pyr/tests/test_version_sync.py"                 # leave ONLY a pytest-style test
    printf 'def test_broken():\n    assert False\n' > "$pyr/tests/test_broken.py"
    _pfout="$(bash "$pyr/tests/run-tests.sh" 2>&1 || true)"
    if grep -qi 'no pytest installed and unittest collected 0' <<<"$_pfout" \
       && ! grep -qE 'PASS[^a-z]*native Py' <<<"$_pfout"; then
      pass "scaffolded native Py runner notes (not false-greens) a pytest-style suite w/o pytest (#100 review)"
    else
      fail "scaffolded native Py runner false-greened a pytest-style suite w/o pytest (#100 review)"
    fi
  else
    skip "pytest importable here — can't exercise the unittest-fallback false-green guard (#100 review)"
  fi
  rm -rf "$pyr" "$pyh"

  # --print-only writes nothing and prints both the settings JSON and the CLAUDE block.
  po="$(mktemp -d)"; poh="$(mktemp -d)"
  _po="$(bash "$BOOTSTRAP" --plugin video-bug-analyzer --portka-standard --print-only --dir "$po" --home "$poh" 2>/dev/null || true)"
  if grep -q 'extraKnownMarketplaces' <<<"$_po" \
     && grep -q 'Bash(git push' <<<"$_po" \
     && grep -q 'BEGIN portka-standard' <<<"$_po" \
     && [[ "$(find "$po" "$poh" -type f | wc -l)" -eq 0 ]]; then
    pass "--print-only emits settings + CLAUDE block and writes nothing"
  else
    fail "--print-only did not emit expected content / wrote files"
  fi
  rm -rf "$po" "$poh"
else
  fail "bootstrap script not found: $BOOTSTRAP"
fi

# --- 11a4. repo-bootstrap 1.14.0: the contract round (#112/#114) -----------------------
section "repo-bootstrap 1.14.0 contract (#114)"
if [[ -f "$BOOTSTRAP" ]]; then
  # A git repo with an OWNER identity in git config — the seeding source.
  c14="$(mktemp -d)"; c14h="$(mktemp -d)"
  git init -q "$c14" 2>/dev/null
  ( cd "$c14" && git config user.name "Repo Owner" && git config user.email owner@example.com )
  _c14out="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$c14" --home "$c14h" 2>&1 || true)"
  _c14cm="$(tr '\n' ' ' < "$c14/.claude/CLAUDE.md")"
  # The stamp is the version in which the BLOCK TEXT last changed (standard-version.txt), which is
  # <= the plugin version — see the (3d-iii) case for why they're deliberately decoupled.
  _pv14="$(grep -v '^[[:space:]]*#' plugins/repo-bootstrap/skills/repo-bootstrap/standard-version.txt | tr -d '[:space:]' | head -1)"
  # (1) The block LEADS with the contract (describe work -> branch/build/test/PR/merge-on-green/
  # hand back the link; deletion = confirmation) and carries the block-version stamp the
  # SessionStart hook compares for staleness.
  if grep -q 'The contract\.' <<<"$_c14cm" \
     && grep -q 'hand back the short PR' <<<"$_c14cm" \
     && grep -q 'deletion is the confirmation' <<<"$_c14cm" \
     && grep -q "portka-standard-version: $_pv14" <<<"$_c14cm"; then
    pass "managed block leads with the contract + carries the current version stamp ($_pv14)"
  else
    fail "managed block missing the contract lead / version stamp ($_pv14)"
  fi
  # (2) --portka-standard auto-enables repo-bootstrap in settings — the plugin whose SessionStart
  # hook applies identity + heals the stop-hook + flags staleness. Without this, bootstrapped repos
  # never RECEIVE authorship fixes (the #109-recurrence root cause).
  if grep -q '"repo-bootstrap@portka-tools": true' "$c14/.claude/settings.json"; then
    pass "--portka-standard auto-enables repo-bootstrap in .claude/settings.json (1.14.0)"
  else
    fail "--portka-standard did not enable the repo-bootstrap plugin in settings"
  fi
  # (3) commit-identity seeded from the repo's own git config (a real owner identity, never noreply).
  if [[ -f "$c14/.claude/commit-identity" ]] \
     && grep -q 'Repo Owner <owner@example.com>' "$c14/.claude/commit-identity"; then
    pass "commit-identity seeded from the repo's git config (1.14.0)"
  else
    fail "commit-identity not seeded from git config"
  fi
  # (3b) An existing declaration is KEPT on re-run; --identity overrides it; garbage exits 2;
  # --identity without --portka-standard is a loud error, not a silent no-op (review finding);
  # and --print-only prints the commit-identity file alongside settings + block (review finding).
  _c14re="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$c14" --home "$c14h" 2>&1 || true)"
  bash "$BOOTSTRAP" --portka-standard --scope project --dir "$c14" --home "$c14h" \
    --identity "Chris Portka <chrisportka@gmail.com>" >/dev/null 2>&1
  bash "$BOOTSTRAP" --portka-standard --scope project --dir "$c14" --home "$c14h" \
    --identity "not-an-identity" >/dev/null 2>&1; _c14bad=$?
  bash "$BOOTSTRAP" --plugin video-bug-analyzer --dir "$c14" --home "$c14h" \
    --identity "Jane Doe <jane@example.com>" >/dev/null 2>&1; _c14solo=$?
  _c14po="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$c14" --home "$c14h" \
    --identity "Print Me <print@example.com>" --print-only 2>/dev/null || true)"
  if grep -q 'commit identity already declared' <<<"$_c14re" \
     && grep -q 'Chris Portka <chrisportka@gmail.com>' "$c14/.claude/commit-identity" \
     && [[ "$_c14bad" -eq 2 ]] && [[ "$_c14solo" -eq 2 ]] \
     && grep -q '===== .claude/commit-identity =====' <<<"$_c14po" \
     && grep -q 'Print Me <print@example.com>' <<<"$_c14po"; then
    pass "commit-identity precedence: kept / overridden / garbage=2 / needs standard / printed in print-only"
  else
    fail "commit-identity precedence wrong (re-rc bad=$_c14bad solo=$_c14solo)"
  fi
  # (3c) noreply@ git config must NOT seed — the NOTE asks for --identity instead.
  nr="$(mktemp -d)"; nrh="$(mktemp -d)"
  git init -q "$nr" 2>/dev/null
  ( cd "$nr" && git config user.name Claude && git config user.email noreply@anthropic.com )
  _nrout="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$nr" --home "$nrh" 2>&1 || true)"
  if [[ ! -f "$nr/.claude/commit-identity" ]] && grep -q 'no commit identity declared' <<<"$_nrout"; then
    pass "a noreply@ git config does not seed commit-identity (NOTE asks for --identity)"
  else
    fail "noreply git config wrongly seeded commit-identity"
  fi
  rm -rf "$nr" "$nrh" "$c14" "$c14h"
  # (3d) 1.14.1 (#116): the declaration is applied to git config BY THIS RUN, not only by the next
  # session's hook — the bootstrapping session is usually the one whose first commits land. Same
  # rule as the hook (unset or a harness noreply@ default), so a deliberate identity survives; and
  # --dry-run says it would apply without touching anything.
  ia="$(mktemp -d)"; iah="$(mktemp -d)"
  git init -q "$ia" 2>/dev/null
  ( cd "$ia" && git config user.name Claude && git config user.email noreply@anthropic.com )
  _iaout="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$ia" --home "$iah" \
    --identity "Declared Person <declared@example.com>" 2>&1 || true)"
  _iae="$( cd "$ia" && git config user.email )"; _ian="$( cd "$ia" && git config user.name )"
  ( cd "$ia" && git config user.name Deliberate && git config user.email deliberate@example.com )
  bash "$BOOTSTRAP" --portka-standard --scope project --dir "$ia" --home "$iah" >/dev/null 2>&1
  _iae2="$( cd "$ia" && git config user.email )"
  # Dry-run parity: back to a harness default (a deliberate identity legitimately suppresses the
  # apply entirely), so the preview line must appear — and still change nothing.
  ( cd "$ia" && git config user.email noreply@anthropic.com )
  _iadry="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$ia" --home "$iah" \
    --identity "Other P <other@example.com>" --dry-run 2>&1 || true)"
  _iae3="$( cd "$ia" && git config user.email )"
  if grep -q "Applied it to this repo's git config now" <<<"$_iaout" \
     && [[ "$_iae" == "declared@example.com" && "$_ian" == "Declared Person" ]] \
     && [[ "$_iae2" == "deliberate@example.com" ]] \
     && grep -q 'would also apply it to this repo.s git config now' <<<"$_iadry" \
     && [[ "$_iae3" == "noreply@anthropic.com" ]]; then
    pass "--identity applies to git config in the SAME run; deliberate identity kept; dry-run writes nothing (#116)"
  else
    fail "immediate identity apply wrong (email='$_iae' after-deliberate='$_iae2' dry='$_iae3')"
  fi
  # (3d-ii) Review findings on the #116 fix: a comment-only/empty declaration must NOT abort the
  # run (the unguarded grep pipeline died under `set -euo pipefail`, leaving the repo
  # half-bootstrapped with no scaffold or CI), and bootstrapping a SUBDIRECTORY of an enclosing
  # repo must not rewrite the PARENT repo's identity (--is-inside-work-tree is true for any subdir).
  ib="$(mktemp -d)"; ibh="$(mktemp -d)"
  git init -q "$ib" 2>/dev/null; mkdir -p "$ib/.claude"
  printf '# TODO: ask the owner which identity to use\n\n' > "$ib/.claude/commit-identity"
  _ibout="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$ib" --home "$ibh" 2>&1)"; _ibrc=$?
  git init -q "$ib/outer" 2>/dev/null; mkdir -p "$ib/outer/sub"
  ( cd "$ib/outer" && git config user.email keep@example.com && git config user.name Keep )
  bash "$BOOTSTRAP" --portka-standard --scope project --dir "$ib/outer/sub" --home "$ibh" \
    --identity "Sub P <sub@example.com>" >/dev/null 2>&1
  _iboe="$( cd "$ib/outer" && git config user.email )"
  if [[ "$_ibrc" -eq 0 ]] && [[ -x "$ib/tests/run-tests.sh" ]] \
     && grep -q 'no declaration line' <<<"$_ibout" \
     && [[ "$_iboe" == "keep@example.com" ]]; then
    pass "comment-only commit-identity doesn't abort the run; a subdir bootstrap can't re-identify the parent repo (review)"
  else
    fail "identity edge cases wrong (rc=$_ibrc parent-email='$_iboe')"
  fi
  rm -rf "$ib" "$ibh"
  # (3d-iii) Review finding: the block's stamp tracks the version in which the BLOCK TEXT last
  # changed (standard-version.txt), NOT the plugin version — otherwise every unrelated plugin fix
  # nags every bootstrapped repo to commit a stamp-only refresh. So a repo stamped at the block
  # version must stay SILENT even when the installed plugin version is higher.
  SVFILE="plugins/repo-bootstrap/skills/repo-bootstrap/standard-version.txt"
  _bver="$(grep -v '^[[:space:]]*#' "$SVFILE" 2>/dev/null | tr -d '[:space:]' | head -1)"
  _plugver="$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' plugins/repo-bootstrap/.claude-plugin/plugin.json | head -1)"
  sb="$(mktemp -d)"; sbh="$(mktemp -d)"
  git init -q "$sb" 2>/dev/null
  bash "$BOOTSTRAP" --portka-standard --scope project --dir "$sb" --home "$sbh" >/dev/null 2>&1
  _sbstamp="$(sed -n 's/.*portka-standard-version: \([0-9][0-9A-Za-z.-]*\).*/\1/p' "$sb/.claude/CLAUDE.md" | head -1)"
  _sbhook="$( cd "$sb" && HOME="$sbh" PORTKA_HOOK_DIRS="$sbh/.claude" \
    CLAUDE_PLUGIN_ROOT="$OLDPWD/plugins/repo-bootstrap" bash "$OLDPWD/$RHOOK" 2>&1 )"
  if [[ -n "$_bver" ]] && [[ "$_sbstamp" == "$_bver" ]] \
     && [[ "$(printf '%s\n%s\n' "$_bver" "$_plugver" | sort -V | head -1)" == "$_bver" ]] \
     && ! grep -q 'fold a refresh' <<<"$_sbhook"; then
    pass "block stamp tracks standard-version.txt ($_bver), not plugin $_plugver — no nag on an unrelated bump (review)"
  else
    fail "block-version stamping wrong (stamp='$_sbstamp' block='$_bver' plugin='$_plugver')"
  fi
  rm -rf "$sb" "$sbh"
  rm -rf "$ia" "$iah"
  # (3e) 1.14.1 (#117): a VERSION file shadowed by a manifest is called out — as a redundancy note
  # when they agree, and as a hard scaffolded-suite FAILURE when they disagree (bumping the ignored
  # file otherwise keeps CI green while shipping the old version everywhere).
  sv="$(mktemp -d)"; svh="$(mktemp -d)"
  printf '0.1.0\n' > "$sv/VERSION"
  printf '{\n  "name": "x",\n  "version": "0.9.0"\n}\n' > "$sv/package.json"
  printf '# Changelog\n\n## [0.9.0]\n- x\n' > "$sv/CHANGELOG.md"
  _svout="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$sv" --home "$svh" 2>&1 || true)"
  _svsuite="$(bash "$sv/tests/run-tests.sh" 2>&1 || true)"
  printf '0.9.0\n' > "$sv/VERSION"                      # now they AGREE -> note, and green again
  _svok="$(bash "$sv/tests/run-tests.sh" 2>&1 || true)"
  if grep -q 'VERSION is SHADOWED and disagrees' <<<"$_svout" \
     && grep -q 'VERSION says 0.1.0 but package.json' <<<"$_svsuite" \
     && grep -qE 'note: VERSION is redundant' <<<"$_svok" \
     && grep -q '0 failed' <<<"$_svok"; then
    pass "shadowed VERSION: bootstrap NOTEs it, scaffolded suite fails on disagreement, notes when redundant (#117)"
  else
    fail "shadowed VERSION handling wrong"
  fi
  rm -rf "$sv" "$svh"
  # (3f) 1.14.1 (#117): --dry-run LISTS the permission rules it would add (a bare count made the
  # permissions half of the preview unreviewable next to the full settings.json it prints).
  dp="$(mktemp -d)"; dph="$(mktemp -d)"
  _dpout="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$dp" --home "$dph" --dry-run 2>&1 || true)"
  # Counts come from the script's own lists, so growing the allowlist doesn't break this test.
  _np="$(grep -m1 "^STD_PERMS_JSON=" "$BOOTSTRAP" | python3 -c "import json,sys; print(len(json.loads(sys.stdin.read().split('=',1)[1].strip().strip(chr(39)))))")"
  _nd="$(grep -m1 "^STD_DENY_JSON=" "$BOOTSTRAP" | python3 -c "import json,sys; print(len(json.loads(sys.stdin.read().split('=',1)[1].strip().strip(chr(39)))))")"
  if grep -q "would add $_np permission rule(s)" <<<"$_dpout" \
     && grep -q "would add $_nd deny rule(s)" <<<"$_dpout" \
     && grep -qF '[dry-run]   + Bash(git status:*)' <<<"$_dpout" \
     && grep -qF '[dry-run]   + mcp__github__merge_pull_request' <<<"$_dpout" \
     && grep -qF '[dry-run]   - Bash(git push --force:*)' <<<"$_dpout" \
     && [[ "$(find "$dp" -type f | wc -l)" -eq 0 ]]; then
    pass "--dry-run lists each permission rule it would add, still writing nothing (#117)"
  else
    fail "dry-run permission listing missing"
  fi
  rm -rf "$dp" "$dph"
  # (3g) 1.15.1 (#126): the scaffolded CI must not run twice per PR commit, and must pin Node for a
  # JS repo instead of inheriting the runner default (`node --test` semantics moved across 18/20/22).
  ci126="$(mktemp -d)"; ci126h="$(mktemp -d)"
  printf '{\n  "name": "x",\n  "version": "0.1.0",\n  "engines": { "node": ">=20" }\n}\n' > "$ci126/package.json"
  printf '# Changelog\n\n## [0.1.0]\n- x\n' > "$ci126/CHANGELOG.md"
  bash "$BOOTSTRAP" --portka-standard --scope project --ci --dir "$ci126" --home "$ci126h" >/dev/null 2>&1
  _wf="$ci126/.github/workflows/validate.yml"
  ci126b="$(mktemp -d)"; ci126bh="$(mktemp -d)"
  bash "$BOOTSTRAP" --portka-standard --scope project --ci --dir "$ci126b" --home "$ci126bh" >/dev/null 2>&1
  _wfb="$ci126b/.github/workflows/validate.yml"
  if [[ -s "$_wf" ]] && grep -q 'branches: \[main\]' "$_wf" \
     && grep -q 'actions/setup-node' "$_wf" && grep -q 'node-version: "20"' "$_wf" \
     && [[ -s "$_wfb" ]] && ! grep -q 'setup-node' "$_wfb" \
     && ! grep -q '__SETUP_NODE__' "$_wf" && ! grep -q '__SETUP_NODE__' "$_wfb" \
     && python3 -c 'import yaml,sys; yaml.safe_load(open(sys.argv[1]))' "$_wf" 2>/dev/null \
     && python3 -c 'import yaml,sys; yaml.safe_load(open(sys.argv[1]))' "$_wfb" 2>/dev/null; then
    pass "scaffolded CI filters push to main and pins Node only for a JS repo (#126)"
  else
    fail "scaffolded CI wrong (js=$(wc -l <"$_wf" 2>/dev/null) non-js=$(wc -l <"$_wfb" 2>/dev/null))"
  fi
  rm -rf "$ci126" "$ci126h" "$ci126b" "$ci126bh"
  # (3i) 1.16.1 (#128): the scaffolded CI fails CLOSED (the standard merges on green, so a PR that
  # deletes the runner must go red), runs with a read-only token and no persisted credentials, is
  # manually re-runnable, and uses Node-24 action majors. Behavioral: run the generated test step
  # in a tree with no runner and require a non-zero exit.
  c128="$(mktemp -d)"; c128h="$(mktemp -d)"
  _c128out="$(bash "$BOOTSTRAP" --ci --dir "$c128" --home "$c128h" 2>&1 || true)"
  _w128="$c128/.github/workflows/validate.yml"
  _step128="$(python3 -c '
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
on = d.get("on", d.get(True))
assert "workflow_dispatch" in on, "no workflow_dispatch"
assert d["permissions"] == {"contents": "read"}, d.get("permissions")
steps = d["jobs"]["validate"]["steps"]
co = [s for s in steps if str(s.get("uses", "")).startswith("actions/checkout@")][0]
assert co["uses"].split("@")[1].split()[0] == "v7", co["uses"]
assert co["with"]["persist-credentials"] is False
print([s for s in steps if s.get("name") == "Run tests"][0]["run"])
' "$_w128" 2>/dev/null || true)"
  _rc128=0; ( cd "$c128" && bash -c "$_step128" ) >/dev/null 2>&1 || _rc128=$?
  if [[ -n "$_step128" && "$_rc128" -ne 0 ]] && ! grep -q 'nothing to validate' "$_w128" \
     && grep -q 'fails closed' <<<"$_c128out"; then
    pass "scaffolded CI fails closed, read-only token, checkout@v7 w/o persisted creds, dispatchable (#128)"
  else
    fail "scaffolded CI not hardened (step='$_step128' rc=$_rc128)"
  fi
  rm -rf "$c128" "$c128h"
  # (3j) 1.16.1 (#128): --portka-standard writes a DENY list for what the standard forbids, merged
  # append-only like allow (an owner's own deny rule survives a refresh), and no deny rule may catch
  # the --force-with-lease push the branch-pinned restart needs (`:*` matches at a word boundary).
  d128="$(mktemp -d)"; d128h="$(mktemp -d)"; mkdir -p "$d128/.claude"
  printf '{\n  "permissions": { "deny": ["Bash(rm -rf:*)"] }\n}\n' > "$d128/.claude/settings.json"
  bash "$BOOTSTRAP" --portka-standard --scope project --dir "$d128" --home "$d128h" >/dev/null 2>&1 || true
  if python3 -c '
import json, sys
p = json.load(open(sys.argv[1]))["permissions"]
deny, allow = p["deny"], p["allow"]
assert "Bash(rm -rf:*)" in deny                        # owner rule kept
for r in ("Bash(git push --force:*)", "Bash(git push origin main:*)",
          "Bash(gh pr merge --admin:*)", "Bash(gh workflow disable:*)", "Bash(gh release create:*)"):
    assert r in deny, r
assert "mcp__github__merge_pull_request" in allow and "Bash(bash tests/run-tests.sh)" in allow
assert not any(a.startswith("Bash(python3") or a.startswith("Bash(gh api") for a in allow)
cmd = "git push --force-with-lease -u origin claude/x"
for r in deny:
    pre = r[len("Bash("):-1]
    pre = pre[:-2] if pre.endswith(":*") else pre
    assert not (cmd == pre or cmd.startswith(pre + " ")), r
' "$d128/.claude/settings.json" 2>/dev/null; then
    pass "--portka-standard merges a deny list append-only that spares --force-with-lease (#128)"
  else
    fail "deny list missing/clobbering or it blocks --force-with-lease"
  fi
  rm -rf "$d128" "$d128h"
  # (3h) 1.15.1 (#126): the scripts.test heads-up was a FALSE POSITIVE for `node --test` — the very
  # script this tool writes — which does discover tests/*.test.mjs. Reassure there; warn only when
  # the existing command plausibly misses it, and name the `node --test tests/` trap in that case.
  ts126="$(mktemp -d)"; ts126h="$(mktemp -d)"
  printf '{\n  "name": "x",\n  "version": "0.1.0",\n  "scripts": { "test": "node --test" }\n}\n' > "$ts126/package.json"
  printf '# Changelog\n\n## [0.1.0]\n- x\n' > "$ts126/CHANGELOG.md"
  _tsok="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$ts126" --home "$ts126h" 2>&1 || true)"
  ts126n="$(mktemp -d)"; ts126nh="$(mktemp -d)"
  printf '{\n  "name": "x",\n  "version": "0.1.0",\n  "scripts": { "test": "mocha spec/" }\n}\n' > "$ts126n/package.json"
  printf '# Changelog\n\n## [0.1.0]\n- x\n' > "$ts126n/CHANGELOG.md"
  _tsw="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$ts126n" --home "$ts126nh" 2>&1 || true)"
  if grep -q "so 'npm test' covers the version sync" <<<"$_tsok" \
     && ! grep -q 'will NOT run' <<<"$_tsok" \
     && grep -q 'Check that it covers' <<<"$_tsw" \
     && grep -q "node --test tests/' does NOT" <<<"$_tsw"; then
    pass "scripts.test heads-up reassures for 'node --test', warns only when it may miss (#126)"
  else
    fail "scripts.test warning still misfires (#126)"
  fi
  rm -rf "$ts126" "$ts126h" "$ts126n" "$ts126nh"
  # (4) Greenfield repo WITH a README but no **Version:** line: the third sync point is inserted
  # under the first H1 (#114 con 4) — and the scaffolded suite is green with it.
  r14="$(mktemp -d)"; r14h="$(mktemp -d)"
  printf '# My App\n\nStuff about my app.\n' > "$r14/README.md"
  bash "$BOOTSTRAP" --portka-standard --scope project --dir "$r14" --home "$r14h" >/dev/null 2>&1
  if grep -q '^> \*\*Version:\*\* 0\.1\.0' "$r14/README.md" \
     && bash "$r14/tests/run-tests.sh" >/dev/null 2>&1; then
    pass "README gains '> **Version:** 0.1.0' under its H1; scaffolded suite green (#114)"
  else
    fail "README Version insertion wrong or scaffolded suite red (#114)"
  fi
  rm -rf "$r14" "$r14h"
  # (4b) Review findings: a setext-heading README (no ATX H1) gets the add-by-hand NOTE in dry-run
  # AND real run (dry-run used to promise an insertion the real run skipped); a CRLF README keeps
  # its line endings — the insert really touches nothing else.
  r14b="$(mktemp -d)"; r14bh="$(mktemp -d)"
  printf 'My App\n======\n\nStuff.\n' > "$r14b/README.md"
  _r14bd="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$r14b" --home "$r14bh" --dry-run 2>&1 || true)"
  if grep -q 'no H1 to anchor one' <<<"$_r14bd" && ! grep -q 'would insert' <<<"$_r14bd"; then
    pass "setext-heading README: dry-run states the real outcome (NOTE, no insertion promise) (review)"
  else
    fail "setext README dry-run parity wrong"
  fi
  rm -rf "$r14b" "$r14bh"
  r14c="$(mktemp -d)"; r14ch="$(mktemp -d)"
  printf '# My App\r\n\r\nCRLF stuff.\r\n' > "$r14c/README.md"
  bash "$BOOTSTRAP" --portka-standard --scope project --dir "$r14c" --home "$r14ch" >/dev/null 2>&1
  if grep -q $'> \*\*Version:\*\* 0\.1\.0\r$' "$r14c/README.md" \
     && grep -q $'CRLF stuff.\r$' "$r14c/README.md"; then
    pass "CRLF README keeps its line endings through the Version insert (review)"
  else
    fail "CRLF README was rewritten (endings changed or line missing)"
  fi
  rm -rf "$r14c" "$r14ch"
  # (5) Branch-pinned repo (main EXISTS, session is on a claude/* branch): the old rename recipe
  # would have pushed the pinned branch AS main — 1.14.0 must instead say the pinned flow applies
  # and NOT emit a rename, in both the real run and --dry-run (#114 con 1/3).
  pb="$(mktemp -d)"; pbh="$(mktemp -d)"
  git init -q "$pb" 2>/dev/null
  # -c commit.gpgsign=false: same guard as the stop-hook tests — CI's real gpg + a bogus key
  # would fail the setup commit and silently invalidate the scenario (review finding).
  ( cd "$pb" && git config user.name t && git config user.email t@example.com \
    && git checkout -qb main && git -c commit.gpgsign=false commit -q --allow-empty -m init \
    && git checkout -qb claude/some-task-var123 )
  _pbdry="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$pb" --home "$pbh" --dry-run 2>&1 || true)"
  _pbout="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$pb" --home "$pbh" 2>&1 || true)"
  # Negative: the rename recipe's command line is `git branch -m <branch> main ...` — grep its
  # PREFIX (the old '... branch -m main' pattern matched nothing, a dead assertion; review finding).
  if grep -q "'main' exists" <<<"$_pbout" \
     && grep -q 'branch-pinned flow applies' <<<"$_pbout" \
     && ! grep -q 'git branch -m ' <<<"$_pbout" \
     && grep -q "branch-pinned flow applies" <<<"$_pbdry" \
     && ! grep -q 'git branch -m ' <<<"$_pbdry"; then
    pass "pinned branch + existing main: pinned-flow note, NO rename recipe (real + dry-run) (#114)"
  else
    fail "pinned-branch normalization wrong (#114): real='$(grep -iE "main|branch" <<<"$_pbout" | head -3)'"
  fi
  # An unborn ORPHAN branch beside an existing main (git checkout --orphan gh-pages) must be left
  # alone — the old order re-pointed HEAD onto main and lost the orphan (review finding).
  ( cd "$pb" && git checkout -q claude/some-task-var123 2>/dev/null; git checkout -q --orphan gh-pages )
  _pborph="$(bash "$BOOTSTRAP" --portka-standard --scope project --dir "$pb" --home "$pbh" 2>&1 || true)"
  _pbhead="$( cd "$pb" && git symbolic-ref --short HEAD )"
  if grep -q 'unborn branch .gh-pages. while .main. exists' <<<"$_pborph" \
     && [[ "$_pbhead" == "gh-pages" ]]; then
    pass "orphan branch beside main is left alone (no HEAD re-point) (1.14.0 review)"
  else
    fail "orphan-branch handling wrong (HEAD='$_pbhead' out='$(grep -i unborn <<<"$_pborph" | head -1)')"
  fi
  rm -rf "$pb" "$pbh"
  # (6) --portka-standard --ci in ONE run: the CI message must recognize the validate.yml IT just
  # wrote (self-referential), not warn about a colliding foreign workflow (#114 con 2).
  ci14="$(mktemp -d)"; ci14h="$(mktemp -d)"
  _ciout="$(bash "$BOOTSTRAP" --portka-standard --ci --scope project --dir "$ci14" --home "$ci14h" 2>&1 || true)"
  ci14d="$(mktemp -d)"; ci14dh="$(mktemp -d)"
  _cidry="$(bash "$BOOTSTRAP" --portka-standard --ci --scope project --dir "$ci14d" --home "$ci14dh" --dry-run 2>&1 || true)"
  if grep -q 'using the validate.yml written above' <<<"$_ciout" \
     && [[ -f "$ci14/.github/workflows/validate.yml" ]] \
     && [[ ! -f "$ci14/.github/workflows/portka-standard.yml" ]] \
     && grep -q 'would use the validate.yml written by --ci above' <<<"$_cidry"; then
    pass "--portka-standard --ci recognizes its own validate.yml (real + dry-run) (#114)"
  else
    fail "--portka-standard --ci self-reference message wrong (#114)"
  fi
  rm -rf "$ci14" "$ci14h" "$ci14d" "$ci14dh"
else
  fail "bootstrap script not found: $BOOTSTRAP"
fi

# --- 11b. app-website-evaluator end-to-end --------------------------------------------
section "app-website-evaluator end-to-end"
EVAL="plugins/app-website-evaluator/skills/app-evaluation/scripts/evaluate-site.sh"
if [[ -f "$EVAL" ]]; then
  if [[ -x "$EVAL" ]]; then pass "evaluate-site.sh is executable"; else fail "evaluate-site.sh not executable"; fi
  if bash "$EVAL" --help >/dev/null 2>&1; then pass "evaluate-site.sh --help exits 0"; else fail "evaluate-site.sh --help failed"; fi
  bash "$EVAL" >/dev/null 2>&1; _ev_rc=$?
  if [[ "$_ev_rc" -eq 2 ]]; then pass "evaluate-site.sh errors without --url/--dir"; else fail "evaluate-site.sh should require an input"; fi
  # Capture then match — piping a live producer into `grep -q` under `set -o pipefail` can SIGPIPE
  # the producer (exit 141) once grep matches and closes the pipe, flaking a false FAIL (issue #21).
  _evdry="$(bash "$EVAL" --url https://example.com --dry-run 2>/dev/null || true)"
  if grep -q 'Dry run' <<<"$_evdry"; then
    pass "evaluate-site.sh --dry-run prints intended fetches (no network)"
  else
    fail "evaluate-site.sh --dry-run did not print"
  fi
  # --dir on a fixture: a complete page passes the key checks; a bare page flags FAILs.
  ev="$(mktemp -d)"
  mkdir -p "$ev/good"
  cat > "$ev/good/index.html" <<'H'
<!doctype html><html lang="en"><head><meta name="viewport" content="width=device-width">
<title>Acme — fast widgets</title><meta name="description" content="Fast widgets for devs.">
<link rel="canonical" href="https://acme.dev/"><link rel="icon" href="/f.ico">
<meta property="og:image" content="https://acme.dev/og.png"></head><body><h1>Acme</h1></body></html>
H
  printf 'User-agent: *\n' > "$ev/good/robots.txt"
  _g="$(bash "$EVAL" --dir "$ev/good" 2>/dev/null || true)"
  if grep -q 'robots.txt present' <<<"$_g" && grep -q 'meta description present' <<<"$_g" && grep -q 'og:image present' <<<"$_g"; then
    pass "evaluate-site.sh --dir credits a well-formed site"
  else
    fail "evaluate-site.sh --dir missed good-site checks"
  fi
  mkdir -p "$ev/bad"
  echo '<html><head><title>x</title></head><body>hi</body></html>' > "$ev/bad/index.html"
  _b="$(bash "$EVAL" --dir "$ev/bad" 2>/dev/null || true)"
  # robots.txt is now WARN, not FAIL (#101 — advisory, not a broken-site failure); og:image absence is
  # still a FAIL, so the bare site still shows a FAIL and the robots gap still surfaces (as a WARN).
  if grep -q 'FAIL' <<<"$_b" && grep -q 'meta description missing' <<<"$_b" && grep -q 'no robots.txt' <<<"$_b"; then
    pass "evaluate-site.sh --dir flags a bare site's gaps"
  else
    fail "evaluate-site.sh --dir didn't flag the bare site"
  fi
  # 1.12.0 (#101): a CSP with 'unsafe-inline' in script-src is still credited but flagged (present !=
  # strong); offline modes note og:image/canonical are presence-checked, not reachability-checked.
  mkdir -p "$ev/weakcsp"
  printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y><meta http-equiv="Content-Security-Policy" content="script-src %s"></head><body><h1>h</h1></body></html>\n' "'self' 'unsafe-inline'" > "$ev/weakcsp/index.html"
  _wc="$(bash "$EVAL" --dir "$ev/weakcsp" 2>/dev/null || true)"
  if grep -qi 'CSP declared via <meta' <<<"$_wc" && grep -qi 'unsafe-inline' <<<"$_wc" && grep -qi 'reachability' <<<"$_wc"; then
    pass "evaluate-site.sh flags CSP unsafe-inline + notes og:image/canonical reachability in --dir (#101)"
  else
    fail "evaluate-site.sh #101 CSP/reachability checks not as expected"
  fi
  # A strong CSP (no unsafe-inline) is credited WITHOUT the unsafe-inline warning (no false positive).
  mkdir -p "$ev/strongcsp"
  printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y><meta http-equiv="Content-Security-Policy" content="script-src %s"></head><body><h1>h</h1></body></html>\n' "'self'" > "$ev/strongcsp/index.html"
  if ! bash "$EVAL" --dir "$ev/strongcsp" 2>/dev/null | grep -qi 'unsafe-inline'; then
    pass "evaluate-site.sh does not warn unsafe-inline on a strong CSP (#101)"
  else
    fail "evaluate-site.sh false-flagged unsafe-inline on a strong CSP (#101)"
  fi
  # 1.12.0 (#101 review): script-src falls back to default-src ONLY when script-src is absent — so a
  # loose default-src 'unsafe-inline' WITH a locked-down script-src must NOT warn (scripts stay safe),
  # while default-src 'unsafe-inline' with NO script-src must warn (scripts fall back to it).
  mkdir -p "$ev/dscsp"
  printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y><meta http-equiv="Content-Security-Policy" content="default-src %s; script-src %s"></head><body><h1>h</h1></body></html>\n' "'unsafe-inline'" "'self'" > "$ev/dscsp/index.html"
  mkdir -p "$ev/dsonly"
  printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y><meta http-equiv="Content-Security-Policy" content="default-src %s"></head><body><h1>h</h1></body></html>\n' "'self' 'unsafe-inline'" > "$ev/dsonly/index.html"
  # capture-then-grep (not `| grep`): the evaluator exits non-zero on a bare site, and under pipefail a
  # `| grep` pipeline would reflect THAT, not the match (issue #21 pattern).
  _dsc="$(bash "$EVAL" --dir "$ev/dscsp" 2>/dev/null || true)"
  _dso="$(bash "$EVAL" --dir "$ev/dsonly" 2>/dev/null || true)"
  if ! grep -qi 'inline scripts' <<<"$_dsc" && grep -qi 'inline scripts' <<<"$_dso"; then
    pass "evaluate-site.sh scopes the unsafe-inline warning to script-src fallback rules (#101 review)"
  else
    fail "evaluate-site.sh unsafe-inline warning ignores script-src/default-src fallback (#101 review)"
  fi
  # 1.13.0 (#110): 'strict-dynamic' makes script-src host/scheme entries INERT — listing a
  # third-party host next to it warns (the SDK may silently fail to load); a clean nonce-only
  # strict-dynamic policy gets an INFO, not a warn.
  mkdir -p "$ev/sdhost" "$ev/sdnonce"
  printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y><meta http-equiv="Content-Security-Policy" content="script-src %s https://x.example.dev"></head><body><h1>h</h1></body></html>\n' "'nonce-a' 'strict-dynamic' 'self' https:" > "$ev/sdhost/index.html"
  printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y><meta http-equiv="Content-Security-Policy" content="script-src %s"></head><body><h1>h</h1></body></html>\n' "'nonce-a' 'strict-dynamic'" > "$ev/sdnonce/index.html"
  _sdh="$(bash "$EVAL" --dir "$ev/sdhost" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' || true)"
  _sdn="$(bash "$EVAL" --dir "$ev/sdnonce" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' || true)"
  if grep -q "WARN.*strict-dynamic' with host/scheme sources" <<<"$_sdh" \
     && ! grep -q "WARN.*strict-dynamic" <<<"$_sdn" \
     && grep -qi "INFO.*strict-dynamic" <<<"$_sdn"; then
    pass "evaluate-site.sh flags strict-dynamic + inert host allow-list; nonce-only reads INFO (#110)"
  else
    fail "evaluate-site.sh strict-dynamic handling wrong (#110)"
  fi
  # 1.13.0 (#107): --url at localhost = a LOCAL EVAL — HTTPS/HSTS report as INFO ("verify on the
  # deployed origin"), never FAIL/WARN, so a localhost run can't under-grade a prod site; a plain
  # http:// NON-local URL still fails.
  _lb="$(mktemp -d)"
  cat > "$_lb/curl" <<'LC'
#!/usr/bin/env bash
case "$*" in
  *-sSI*) printf 'HTTP/1.1 200 OK\ncontent-type: text/html\n' ;;
  *"-o /dev/null"*) echo 200 ;;
  *robots.txt*|*sitemap*|*llms*|*security.txt*) exit 22 ;;
  *) printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y></head><body><h1>h</h1></body></html>\n' ;;
esac
LC
  chmod +x "$_lb/curl"
  _lo="$(PATH="$_lb:$PATH" bash "$EVAL" --url http://localhost:3201 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' || true)"
  _le="$(PATH="$_lb:$PATH" bash "$EVAL" --url http://example.com 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' || true)"
  if grep -q 'INFO  local eval (localhost)' <<<"$_lo" \
     && grep -q 'INFO  local eval — HSTS not scored' <<<"$_lo" \
     && ! grep -q 'FAIL  not HTTPS' <<<"$_lo" \
     && grep -q 'FAIL  not HTTPS' <<<"$_le"; then
    pass "evaluate-site.sh: localhost eval scores HTTPS/HSTS as INFO; non-local http still FAILs (#107)"
  else
    fail "evaluate-site.sh localhost-eval handling wrong (#107)"
  fi
  rm -rf "$_lb"
  # Scoring (1.2.0): a Scorecard with a weighted overall that rates a complete site ABOVE a bare
  # one. (Compare numeric scores — robust to the ANSI colour codes around the grade letter.)
  _ovscore() { bash "$EVAL" --dir "$1" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' \
                 | grep 'Overall (weighted)' | grep -oE '[0-9]+' | head -1; }
  _gs="$(bash "$EVAL" --dir "$ev/good" 2>/dev/null || true)"
  _good_sc="$(_ovscore "$ev/good")"; _bad_sc="$(_ovscore "$ev/bad")"
  if grep -q 'Scorecard' <<<"$_gs" && [[ -n "$_good_sc" && -n "$_bad_sc" && "$_good_sc" -gt "$_bad_sc" ]]; then
    pass "evaluate-site.sh scorecard rates a complete site above a bare one ($_good_sc > $_bad_sc)"
  else
    fail "evaluate-site.sh scorecard not discriminating (good=$_good_sc bad=$_bad_sc)"
  fi
  # --json: pure-JSON stdout with overall.score + per-dimension grades (needs python3).
  if command -v python3 >/dev/null 2>&1; then
    if bash "$EVAL" --dir "$ev/good" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert isinstance(d["overall"]["score"],int) and d["overall"]["grade"]
assert d["dimensions"] and all("score" in x and "grade" in x for x in d["dimensions"])
assert d["tally"]["fail"]==0
' 2>/dev/null; then
      pass "evaluate-site.sh --json emits a valid machine-readable scorecard"
    else
      fail "evaluate-site.sh --json output is not valid/complete"
    fi
  else
    skip "python3 not installed (evaluate-site.sh --json)"
  fi
  # 1.3.0 (#63): dir mode stars the overall grade and names the unscored weight.
  _cov="$(bash "$EVAL" --dir "$ev/good" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g')"
  if grep -q 'computed over' <<<"$_cov" && grep -q 'unscored: ' <<<"$_cov" \
     && grep -qE 'overall [0-9]+/100 \([A-F]\*\)' <<<"$_cov" \
     && grep -q 'run --url' <<<"$_cov"; then
    pass "scorecard stars a partial-coverage grade + names unscored dims + hints --url (#63)"
  else
    fail "partial-coverage star/note missing from dir-mode scorecard"
  fi
  # 1.3.0 (#63): JSON-LD is parse-validated — broken JSON-LD FAILs; rich types are credited.
  if command -v python3 >/dev/null 2>&1; then
    mkdir -p "$ev/ld" "$ev/ldbad"
    cat > "$ev/ld/index.html" <<'H'
<!doctype html><html lang="en"><head><title>t</title>
<script type="application/ld+json">{"@context":"https://schema.org","@type":"FAQPage","mainEntity":[]}</script>
</head><body><h1>t</h1></body></html>
H
    cat > "$ev/ldbad/index.html" <<'H'
<!doctype html><html><head><title>t</title>
<script type="application/ld+json">{"@type": "Article", broken}</script>
</head><body>hi</body></html>
H
    _ldg="$(bash "$EVAL" --dir "$ev/ld" 2>/dev/null)"
    _ldb="$(bash "$EVAL" --dir "$ev/ldbad" 2>/dev/null)"
    if grep -q 'JSON-LD parses cleanly' <<<"$_ldg" && grep -q 'rich schema types present (FAQPage)' <<<"$_ldg" \
       && grep -q 'fail to parse' <<<"$_ldb"; then
      pass "AI-readiness parse-validates JSON-LD and credits rich schema types (#63)"
    else
      fail "JSON-LD validation/rich-type checks not as expected"
    fi
    # Unquoted type attribute is valid HTML — must still be detected (review finding).
    # (Capture then match — grep -q on a live pipe can SIGPIPE the producer under pipefail; #21.)
    mkdir -p "$ev/lduq"
    printf '<html><head><title>t</title><script type=application/ld+json>{"@type":"Article"}</script></head><body>x</body></html>\n' > "$ev/lduq/index.html"
    _lduq="$(bash "$EVAL" --dir "$ev/lduq" 2>/dev/null || true)"
    if grep -q 'JSON-LD parses cleanly' <<<"$_lduq"; then
      pass "AI-readiness detects JSON-LD with an unquoted type attribute"
    else
      fail "unquoted type= JSON-LD went undetected"
    fi
    # --json carries the coverage fields.
    if bash "$EVAL" --dir "$ev/good" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin)
o=d["overall"]
assert isinstance(o["coverage_weight_pct"],int) and o["coverage_weight_pct"]<100
assert "Security / hygiene" in o["unscored"]
' 2>/dev/null; then
      pass "--json reports coverage_weight_pct + unscored dimensions"
    else
      fail "--json coverage fields missing/wrong"
    fi
  else
    skip "python3 not installed (JSON-LD validation tests)"
  fi
  # 1.3.1 (#67): Prettier splits a long tag across lines; the checker must still read the attributes
  # (grep is line-oriented, so a multi-line <meta …> was reported "missing"). And Vite's
  # type="module" scripts must NOT be flagged render-blocking — module scripts defer by spec.
  mkdir -p "$ev/vite"
  cat > "$ev/vite/index.html" <<'H'
<!doctype html>
<html lang="en">
  <head>
    <meta
      name="viewport"
      content="width=device-width, initial-scale=1.0"
    />
    <meta
      name="description"
      content="A prettier-formatted Vite single-page app."
    />
    <title>Vite SPA — multiline meta</title>
    <meta
      property="og:description"
      content="share text split across lines"
    />
    <script type="module" crossorigin src="/assets/index-abc123.js"></script>
  </head>
  <body><h1>Hi</h1></body>
</html>
H
  _vite="$(bash "$EVAL" --dir "$ev/vite" 2>/dev/null || true)"
  if grep -q 'viewport meta present' <<<"$_vite" \
     && grep -q 'meta description present' <<<"$_vite" \
     && grep -q 'og:description present' <<<"$_vite" \
     && ! grep -q 'render-blocking' <<<"$_vite"; then
    pass "evaluate-site.sh reads multi-line (Prettier) meta + treats type=module as deferred (#67)"
  else
    fail "multi-line meta / module-script handling not as expected (#67)"
  fi
  # A classic external <script src> with no async/defer/module is still flagged render-blocking, and
  # a genuinely missing description still FAILs — the flattening fix must not mask real gaps.
  mkdir -p "$ev/blk"
  printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y><script src="/app.js"></script></head><body><h1>h</h1></body></html>\n' > "$ev/blk/index.html"
  _blk="$(bash "$EVAL" --dir "$ev/blk" 2>/dev/null || true)"
  if grep -q 'render-blocking' <<<"$_blk"; then
    pass "evaluate-site.sh still flags a classic render-blocking <script> (no false negative, #67)"
  else
    fail "evaluate-site.sh missed a genuine render-blocking script (#67)"
  fi
  # Attribute-boundary (review finding on #67): async/defer/module must be matched as real
  # attributes, not letters inside a src URL — `/js/defer.min.js` is a blocking classic script.
  mkdir -p "$ev/urlkw"
  printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y><script src="/js/defer.min.js"></script></head><body><h1>h</h1></body></html>\n' > "$ev/urlkw/index.html"
  _urlkw="$(bash "$EVAL" --dir "$ev/urlkw" 2>/dev/null || true)"
  if grep -q 'render-blocking' <<<"$_urlkw"; then
    pass "evaluate-site.sh counts a classic <script src=/js/defer.min.js> as render-blocking (URL keyword ≠ attribute)"
  else
    fail "evaluate-site.sh mis-read 'defer' in a src URL as a defer attribute (#67 review)"
  fi
  # 1.11.0 (#97): a render-blocking STYLESHEET is flagged too, not just scripts. A cross-origin
  # <link rel=stylesheet> (e.g. Google Fonts — the reporter's largest first-paint risk) warns; a
  # media="print" swap does not; and "render-blocking" stays out of the non-blocking/no-CSS paths so
  # the #67 module test (which asserts NO 'render-blocking') keeps holding.
  mkdir -p "$ev/gfont"
  printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y><link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter"></head><body><h1>h</h1></body></html>\n' > "$ev/gfont/index.html"
  _gf="$(bash "$EVAL" --dir "$ev/gfont" 2>/dev/null || true)"
  mkdir -p "$ev/pcss"
  printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y><link rel="stylesheet" href="https://cdn.example/a.css" media="print"></head><body><h1>h</h1></body></html>\n' > "$ev/pcss/index.html"
  _pc="$(bash "$EVAL" --dir "$ev/pcss" 2>/dev/null || true)"
  if grep -qi 'cross-origin render-blocking stylesheet' <<<"$_gf" \
     && ! grep -qi 'render-blocking stylesheet' <<<"$_pc"; then
    pass "evaluate-site.sh flags a cross-origin render-blocking stylesheet; skips a media=print swap (#97)"
  else
    fail "evaluate-site.sh stylesheet render-block detection wrong (#97)"
  fi
  # 1.11.0 (#97 review): a rel="preload" async-CSS swap carries `this.rel='stylesheet'` inside onload="";
  # that literal must NOT be read as a render-blocking stylesheet (rel is matched as a real attribute,
  # led by whitespace — the in-JS occurrence is preceded by `.`). The link is genuinely non-blocking.
  mkdir -p "$ev/swap"
  printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y><link rel="preload" as="style" href="/a.css" onload="this.rel=%s"></head><body><h1>h</h1></body></html>\n' "'stylesheet'" > "$ev/swap/index.html"
  _sw="$(bash "$EVAL" --dir "$ev/swap" 2>/dev/null || true)"
  if ! grep -qi 'render-blocking stylesheet' <<<"$_sw" \
     && grep -qi 'no <link rel="stylesheet"> in the source' <<<"$_sw"; then
    pass "evaluate-site.sh treats a rel=preload onload async-CSS swap as non-blocking (#97 review)"
  else
    fail "evaluate-site.sh mis-read this.rel='stylesheet' in onload as a render-blocking stylesheet (#97 review)"
  fi
  # 1.4.0 (#79): --html scores pre-fetched HTML with no origin fetch (for sandbox egress proxies).
  # A file, or - for stdin; --headers feeds the live security-header checks without curl.
  mkdir -p "$ev/pf"
  cat > "$ev/pf/page.html" <<'H'
<!doctype html><html lang="en"><head><title>Prefetched — MCP</title>
<meta name="description" content="fetched by an MCP tool, scored without curl">
<meta name="viewport" content="width=device-width"><meta property="og:image" content="https://ex.dev/og.png">
<link rel="canonical" href="https://ex.dev/"><script src="/app.js" type="module"></script>
</head><body><h1>x</h1></body></html>
H
  cat > "$ev/pf/headers.txt" <<'H'
HTTP/2 200
strict-transport-security: max-age=63072000
content-security-policy: default-src 'self'
x-content-type-options: nosniff
referrer-policy: no-referrer
H
  _pf="$(bash "$EVAL" --html "$ev/pf/page.html" 2>/dev/null || true)"
  if grep -q 'HTML mode' <<<"$_pf" && grep -q 'meta description present' <<<"$_pf" \
     && grep -q 'security.txt: could not determine' <<<"$_pf"; then
    pass "evaluate-site.sh --html scores pre-fetched HTML without an origin fetch (#79)"
  else
    fail "--html mode did not score pre-fetched HTML as expected (#79)"
  fi
  _pfs="$(bash "$EVAL" --html - < "$ev/pf/page.html" 2>/dev/null || true)"
  if grep -q 'HTML from stdin' <<<"$_pfs" && grep -q '<title> present' <<<"$_pfs"; then
    pass "evaluate-site.sh --html - reads HTML from stdin (#79)"
  else
    fail "--html - (stdin) did not read/score piped HTML (#79)"
  fi
  _pfh="$(bash "$EVAL" --html "$ev/pf/page.html" --headers "$ev/pf/headers.txt" 2>/dev/null || true)"
  if grep -q 'HSTS header set' <<<"$_pfh" && grep -q 'Content-Security-Policy header set' <<<"$_pfh" \
     && grep -q 'X-Content-Type-Options set' <<<"$_pfh"; then
    pass "evaluate-site.sh --html --headers scores live security headers without curl (#79)"
  else
    fail "--headers did not feed the security-header checks in --html mode (#79)"
  fi
  # --headers requires --html; --html - and --headers - can't both read stdin.
  bash "$EVAL" --headers "$ev/pf/headers.txt" >/dev/null 2>&1; _hrc=$?
  echo x | bash "$EVAL" --html - --headers - >/dev/null 2>&1; _s2rc=$?
  if [[ "$_hrc" -eq 2 && "$_s2rc" -eq 2 ]]; then
    pass "evaluate-site.sh rejects --headers without --html and both-stdin (#79)"
  else
    fail "argument guards for --headers/--html wrong (headers-only=$_hrc both-stdin=$_s2rc, want 2/2)"
  fi
  # 1.4.0 (#79): source-visible Security is SCORED in --dir/--html (a static host can't set headers).
  # meta CSP + a shipped security.txt + zero third-party <script> origins => Security is no longer n/a.
  mkdir -p "$ev/sec/.well-known"
  cat > "$ev/sec/index.html" <<'H'
<!doctype html><html lang="en"><head>
<meta http-equiv="Content-Security-Policy" content="default-src 'self'">
<meta name="viewport" content="width=device-width"><title>Secure static site</title>
<meta name="description" content="dependency-free static app"><link rel="canonical" href="https://ex.dev/">
<meta property="og:image" content="https://ex.dev/og.png"><script src="/app.js" defer></script>
</head><body><h1>hi</h1></body></html>
H
  printf 'User-agent: *\n' > "$ev/sec/robots.txt"
  printf 'Contact: mailto:s@ex.dev\nExpires: 2027-01-01T00:00:00Z\n' > "$ev/sec/.well-known/security.txt"
  _sec="$(bash "$EVAL" --dir "$ev/sec" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' || true)"
  if grep -q 'CSP declared via <meta http-equiv>' <<<"$_sec" \
     && grep -q 'no third-party <script> origins' <<<"$_sec" \
     && grep -q 'security.txt present' <<<"$_sec" \
     && grep -qE 'Security / hygiene +[0-9]+% +[0-9]+ ' <<<"$_sec"; then
    pass "evaluate-site.sh scores source-visible Security in --dir mode (meta CSP + security.txt + no 3p scripts) (#79)"
  else
    fail "source-visible Security sub-score not credited/scored in --dir mode (#79)"
  fi
  # 1.16.1 (#128): present in the TREE is not present on the SITE — upload-pages-artifact drops
  # dot-paths unless include-hidden-files is set, so a Pages workflow without it means
  # /.well-known/security.txt never ships. Warn then; with the flag, credit it (tree-scoped wording).
  cp -R "$ev/sec" "$ev/secpg"; mkdir -p "$ev/secpg/.github/workflows"
  printf 'jobs:\n  build:\n    steps:\n      - uses: actions/upload-pages-artifact@v4\n        with:\n          path: .\n' \
    > "$ev/secpg/.github/workflows/pages.yml"
  _pg1="$(bash "$EVAL" --dir "$ev/secpg" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' || true)"
  printf '          include-hidden-files: true\n' >> "$ev/secpg/.github/workflows/pages.yml"
  _pg2="$(bash "$EVAL" --dir "$ev/secpg" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' || true)"
  if grep -q "pages.yml uploads with upload-pages-artifact and no 'include-hidden-files: true'" <<<"$_pg1" \
     && grep -q 'NOT published' <<<"$_pg1" \
     && grep -q 'security.txt present in this tree' <<<"$_pg2" \
     && ! grep -q 'NOT published' <<<"$_pg2"; then
    pass "evaluate-site.sh --dir: a Pages artifact that drops .well-known/ is flagged, not credited (#128)"
  else
    fail "--dir security.txt credit ignores the Pages artifact dropping dot-paths (#128)"
  fi
  # Third-party <script> origins are flagged (supply-chain surface), excluding same-origin/relative.
  mkdir -p "$ev/tp"
  printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y><script src="https://cdn.example.net/x.js"></script><script src="/local.js"></script></head><body><h1>h</h1></body></html>\n' > "$ev/tp/index.html"
  _tp="$(bash "$EVAL" --dir "$ev/tp" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' || true)"
  if grep -qE '1 third-party <script> origin.*cdn\.example\.net' <<<"$_tp"; then
    pass "evaluate-site.sh flags third-party <script> origins and ignores same-origin srcs (#79)"
  else
    fail "third-party <script> origin accounting wrong (#79)"
  fi
  # --dir foot-gun: a source tree (package.json build script) warns to point at the built output.
  mkdir -p "$ev/srctree"
  printf '{"scripts":{"build":"vite build"}}\n' > "$ev/srctree/package.json"
  echo '<!doctype html><html lang=en><head><title>t</title></head><body>x</body></html>' > "$ev/srctree/index.html"
  _st="$(bash "$EVAL" --dir "$ev/srctree" 2>/dev/null || true)"
  if grep -q 'looks like a source tree' <<<"$_st" && grep -q 'BUILT/deployed' <<<"$_st"; then
    pass "evaluate-site.sh warns when --dir points at a source tree, not the build (#79)"
  else
    fail "--dir source-tree foot-gun warning missing (#79)"
  fi
  # 1.7.0 (#86): --url on a subpath deploy (GitHub *project* Pages) flags that crawlers read
  # robots.txt only from the HOST ROOT, and probes it. Fake curl: page/headers ok, host-root
  # robots.txt = 404 (ineffective), subpath robots.txt = 200. Assert the caveat + the host-root warn.
  _cbin="$ev/curlbin"; mkdir -p "$_cbin"
  cat > "$_cbin/curl" <<'CURL'
#!/usr/bin/env bash
url="${@: -1}"
case "$*" in
  *"-o /dev/null"*)   # http_code probe (root_has / root_url_has)
    case "$url" in
      https://user.github.io/robots.txt) echo 404 ;;   # HOST-ROOT robots MISSING (what crawlers read)
      *robots.txt) echo 200 ;;                          # subpath robots.txt present (ignored by crawlers)
      *) echo 404 ;;
    esac ;;
  *-sSI*) printf 'HTTP/2 200\n' ;;
  *) printf '<!doctype html><html lang="en"><head><title>t</title><meta name="viewport" content="x"><meta name="description" content="y"><meta property="og:image" content="x"><link rel="canonical" href="x"></head><body><h1>h</h1></body></html>\n' ;;
esac
CURL
  chmod +x "$_cbin/curl"
  _sub="$(PATH="$_cbin:$PATH" bash "$EVAL" --url https://user.github.io/repo/ 2>&1 | sed 's/\x1b\[[0-9;]*m//g' || true)"
  if grep -q 'served under a subpath (/repo/)' <<<"$_sub" \
     && grep -q 'no robots.txt at the host root' <<<"$_sub"; then
    pass "evaluate-site.sh --url flags a subpath deploy and probes host-root robots.txt (#86)"
  else
    fail "--url project-Pages subpath robots.txt caveat missing (#86)"
  fi
  # 1.10.0 (handoff review): weight_for()'s case keys must byte-match every sec "..." label — a
  # renamed dimension silently falls to the default weight and desyncs the published weights.
  if python3 - "$EVAL" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
labels = set(re.findall(r'^sec "([^"]+)"$', src, re.M))
case_block = src.split("weight_for() {", 1)[1].split("}", 1)[0]
keys = set(re.findall(r'"([^"]+)"\)\s+echo\s+\d+', case_block))
weights = [int(w) for w in re.findall(r'"\S[^"]*"\)\s+echo\s+(\d+)', case_block)]
assert labels, "no sec labels found"
assert labels == keys, f"sec labels {sorted(labels)} != weight_for keys {sorted(keys)}"
assert sum(weights) == 100, f"explicit weights sum to {sum(weights)}, expected 100"
PY
  then
    pass "evaluate-site.sh dimension labels byte-match weight_for keys; weights sum to 100 (handoff)"
  else
    fail "evaluate-site.sh weight_for/sec label desync (a rename fell to the default weight)"
  fi
  # 1.9.0 (#90): a fully-scored run (every dimension has a scored check) must not emit
  # "UNSCORED: unbound variable" — the array is empty-but-set now, and the grade is unstarred.
  mkdir -p "$ev/full/.well-known"
  cat > "$ev/full/index.html" <<'H'
<!doctype html><html lang="en"><head>
<meta http-equiv="Content-Security-Policy" content="default-src 'self'">
<meta name="viewport" content="width=device-width"><title>Full</title>
<meta name="description" content="d"><link rel="canonical" href="https://f.dev/">
<link rel="icon" href="/f.ico"><meta property="og:image" content="https://f.dev/og.png">
<script type="application/ld+json">{"@context":"https://schema.org","@type":"FAQPage","mainEntity":[]}</script>
<img src="x.png" loading="lazy">
</head><body><h1>f</h1></body></html>
H
  printf 'User-agent: *\n' > "$ev/full/robots.txt"; printf '<urlset/>' > "$ev/full/sitemap.xml"
  printf '# llms\n' > "$ev/full/llms.txt"; printf 'Contact: mailto:x@f.dev\n' > "$ev/full/.well-known/security.txt"
  _full="$(bash "$EVAL" --dir "$ev/full" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' || true)"
  if ! grep -q 'unbound variable' <<<"$_full" && grep -qE 'overall [0-9]+/100 \([A-F]\)\.' <<<"$_full"; then
    pass "evaluate-site.sh all-scored run: no unbound-variable error, unstarred full-coverage grade (#90)"
  else
    fail "all-scored run regressed (#90): $(grep -m1 'unbound' <<<"$_full")"
  fi
  # 1.9.0 (#91): behind a filtering proxy (page GET fails), origin-file probe misses downgrade to
  # INFO "could not verify" (never FAIL), and the header-fetch recipe hint prints when headers worked.
  _pbin="$ev/proxybin"; mkdir -p "$_pbin"
  cat > "$_pbin/curl" <<'CURL'
#!/usr/bin/env bash
case "$*" in
  *"-o /dev/null"*) echo 403 ;;
  *-sSI*) printf 'HTTP/2 200\nstrict-transport-security: max-age=1\n' ;;
  *) exit 22 ;;
esac
CURL
  chmod +x "$_pbin/curl"
  _px="$(PATH="$_pbin:$PATH" bash "$EVAL" --url https://blocked.example 2>&1 | sed 's/\x1b\[[0-9;]*m//g' || true)"
  if grep -q 'robots.txt: could not verify' <<<"$_px" \
     && ! grep -q 'FAIL  robots.txt missing' <<<"$_px" \
     && grep -q 'reuse it offline' <<<"$_px"; then
    pass "evaluate-site.sh --url behind a filter: probe misses are INFO not FAIL + header recipe hint (#91)"
  else
    fail "--url filtered-network downgrade / header hint missing (#91)"
  fi
  # 1.9.0 (#91): hybrid --url + --html scores the provided HTML while running live probes.
  printf '<!doctype html><html lang=en><head><title>t</title><meta name=viewport content=x><meta name=description content=y><meta property=og:image content=z><link rel=canonical href=c></head><body><h1>h</h1></body></html>\n' > "$ev/hy.html"
  _hy="$(PATH="$_pbin:$PATH" bash "$EVAL" --url https://blocked.example --html "$ev/hy.html" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' || true)"
  if grep -q 'hybrid mode' <<<"$_hy" && grep -q 'meta description present' <<<"$_hy" \
     && grep -q 'HSTS header set' <<<"$_hy"; then
    pass "evaluate-site.sh --url --html hybrid: provided HTML + live header probes in one card (#91)"
  else
    fail "hybrid --url --html mode not as expected (#91)"
  fi
  bash "$EVAL" --url http://x --dir . >/dev/null 2>&1; _g1=$?
  bash "$EVAL" --url http://x --html "$ev/hy.html" --headers h.txt >/dev/null 2>&1; _g2=$?
  if [[ "$_g1" -eq 2 && "$_g2" -eq 2 ]]; then
    pass "evaluate-site.sh rejects --url+--dir and --url+--headers combos (#91)"
  else
    fail "input-combo guards wrong (url+dir=$_g1 url+headers=$_g2, want 2/2)"
  fi
  rm -rf "$ev"
else
  fail "evaluate-site.sh not found: $EVAL"
fi

# --- 11c. accessibility dimension (#122) -----------------------------------------------
# a11y-check.py applies a page's own CSS to its HTML, so its tests are Python (tests/a11y/): the CSS
# engine against answers recorded from a real Chromium, every rule, and evaluate-site.sh end to end.
# Each test is one PASS/FAIL here; a crash or a short run can't read as green.
section "accessibility dimension (#122)"
if command -v python3 >/dev/null 2>&1; then
  _ay_out="$(python3 tests/a11y/test_a11y.py --tsv 2>/tmp/a11y-tests.$$.err)"; _ay_rc=$?
  _ay_n=0
  while IFS=$'\t' read -r _ay_st _ay_name; do
    [[ -n "$_ay_name" ]] || continue
    _ay_n=$((_ay_n + 1))
    if [[ "$_ay_st" == pass ]]; then pass "a11y $_ay_name"; else fail "a11y $_ay_name"; fi
  done <<<"$_ay_out"
  if [[ "$_ay_rc" -ne 0 || "$_ay_n" -lt 50 ]]; then
    tail -40 "/tmp/a11y-tests.$$.err"
    fail "accessibility tests: $_ay_n ran, exit $_ay_rc (details above)"
  fi
  rm -f "/tmp/a11y-tests.$$.err"
else
  skip "python3 not installed (accessibility tests)"
fi

# --- 12. ffmpeg static fallback wired -------------------------------------------------
section "ffmpeg static fallback"
# the static download now lives ONLY in extract-frames.sh (the hook defers it to
# first use; since 1.15.0 it doesn't install at all, and its hook timeout is 10s). Check the
# extractor for the installer (now consent-gated), and the
# hook for its immediate degraded-path message instead.
EXTRACT="$SCRIPT"   # same file as SCRIPT (top of suite) — one source of truth for the path
HOOK="plugins/video-bug-analyzer/hooks/ensure-ffmpeg.sh"
if grep -q 'install_ffmpeg_static' "$EXTRACT"; then
  pass "static ffmpeg fallback present: $EXTRACT"
else
  fail "static ffmpeg fallback missing: $EXTRACT"
fi
# the hook must NOT do the slow download, but MUST surface the SessionStart fallback.
if grep -q 'install_ffmpeg_static' "$HOOK"; then
  fail "hook should not run the slow static download (install_ffmpeg_static present): $HOOK"
elif grep -q 'additionalContext' "$HOOK" && grep -qi 'screenshot' "$HOOK"; then
  pass "hook surfaces SessionStart fallback (additionalContext + screenshot): $HOOK"
else
  fail "hook missing additionalContext/screenshot fallback message: $HOOK"
fi

# --- 13. new flags documented + feedback assembler ------------------------------------
section "flags + feedback assembler"
HELP="$(bash "$EXTRACT" --help 2>/dev/null)"
for flag in "--text" "--strip" "--edge" "--unique"; do
  if grep -qF -- "$flag" <<<"$HELP"; then
    pass "extract-frames --help documents $flag"
  else
    fail "extract-frames --help missing $flag"
  fi
done
FEEDBACK="plugins/video-bug-analyzer/skills/video-bug-analysis/scripts/report-feedback.sh"
if [[ -x "$FEEDBACK" ]]; then
  pass "report-feedback.sh present + executable"
else
  fail "report-feedback.sh missing or not executable: $FEEDBACK"
fi
if bash "$FEEDBACK" --help >/dev/null 2>&1; then
  pass "report-feedback.sh --help exits 0"
else
  fail "report-feedback.sh --help did not exit 0"
fi
# With sample args it must emit the prefilled issue URL + the copy-paste report.
fb_out="$(CLAUDE_PLUGIN_ROOT=plugins/video-bug-analyzer bash "$FEEDBACK" \
  --env CLI --ran 'x' --outcome 'y' --notes 'z' 2>/dev/null)"
if grep -q 'cportka/claude-plugins/issues/new' <<<"$fb_out" \
   && grep -q 'copy below into the Plugin feedback issue' <<<"$fb_out"; then
  pass "report-feedback.sh emits issue URL + copy-paste report"
else
  fail "report-feedback.sh did not emit URL + report"
fi

# --dry-run prints the ffmpeg command without running it (no ffmpeg required, no files).
section "--dry-run command printing"
dr_tmp="$(mktemp -d)"; : >"$dr_tmp/clip.mov"
dr_out="$(bash "$EXTRACT" --video "$dr_tmp/clip.mov" --fps 8 --contact --out "$dr_tmp/o" --dry-run 2>/dev/null)"
if grep -q '^ffmpeg ' <<<"$dr_out" && grep -q 'tile=' <<<"$dr_out"; then
  pass "--dry-run prints a copy-pasteable ffmpeg command"
else
  fail "--dry-run did not print an ffmpeg command"
fi
if [[ ! -d "$dr_out/o" && ! -e "$dr_tmp/o" ]]; then
  pass "--dry-run wrote no output dir"
else
  fail "--dry-run created output unexpectedly"
fi
rm -rf "$dr_tmp"
# capture --help once and match a here-string — `--help | grep -q`
# under `set -o pipefail` can SIGPIPE the producer and flake (false "missing flag").
# derive the flag list from the argparse case arms instead of a
# hardcoded list, so every current/future --flag is auto-checked for documentation (no manual
# upkeep). Matches "  --flag)" and the alias form "  --flag|--other)".
_help="$(bash "$EXTRACT" --help 2>/dev/null || true)"
mapfile -t _flags < <(grep -oE '^[[:space:]]*--[a-z][a-z-]*[)|]' "$SCRIPT_ABS" | tr -d ' )|' | sort -u)
[[ ${#_flags[@]} -ge 20 ]] || fail "flag extraction found only ${#_flags[@]} flags (parser changed?)"
_undoc=""
for f in "${_flags[@]}"; do
  grep -qF -- "$f" <<<"$_help" || _undoc="$_undoc $f"
done
if [[ -z "$_undoc" ]]; then
  pass "every argparse --flag (${#_flags[@]}) is documented in --help"
else
  fail "--help missing flags:$_undoc"
fi
nf_tmp="$(mktemp -d)"; : >"$nf_tmp/clip.mov"
_diff_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --fps 4 --diff --dry-run 2>/dev/null || true)"
if grep -q 'tblend=all_mode=difference' <<<"$_diff_dry"; then
  pass "--diff --dry-run prints the tblend command"
else
  fail "--diff --dry-run did not print tblend"
fi
_ls_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --list-scenes --dry-run 2>/dev/null || true)"
if grep -q 'showinfo' <<<"$_ls_dry"; then
  pass "--list-scenes --dry-run prints the showinfo command"
else
  fail "--list-scenes --dry-run did not print showinfo"
fi
# --crop --dry-run: the crop filter is inserted before scale in the vf chain (issue #23).
_crop_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --fps 4 --crop 320:120:40:900 --dry-run 2>/dev/null || true)"
if grep -q 'crop=320:120:40:900' <<<"$_crop_dry"; then
  pass "--crop --dry-run inserts the crop filter"
else
  fail "--crop --dry-run did not print crop="
fi
# --blackdetect --dry-run prints the blackdetect command, with --crop prepended (issue #25).
_bd_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --blackdetect --crop 600:564:0:0 --black-ratio 0.9 --dry-run 2>/dev/null || true)"
# %q escapes the inter-filter comma (\,), so match each filter segment separately.
if grep -q 'blackdetect=d=0.1:pic_th=0.9' <<<"$_bd_dry" && grep -q 'crop=600:564:0:0' <<<"$_bd_dry"; then
  pass "--blackdetect --dry-run prints the (cropped) blackdetect command"
else
  fail "--blackdetect --dry-run did not print the blackdetect command"
fi
# --ocr-roi --dry-run prints the crop+fps sampling command and a tesseract note (issue #27),
# and needs no tesseract to do so.
_ocr_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --ocr-roi 180:40:20:8 --fps 2 --dry-run 2>/dev/null || true)"
if grep -q 'crop=180:40:20:8' <<<"$_ocr_dry" && grep -qi 'tesseract' <<<"$_ocr_dry"; then
  pass "--ocr-roi --dry-run prints the sampling command + tesseract step"
else
  fail "--ocr-roi --dry-run did not print the expected command"
fi
# --measure --dry-run prints the PGM-extraction command + a threshold note (dark vs bright).
_meas_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --measure 400:400:760:340 --fps 5 --dry-run 2>/dev/null || true)"
_measb_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --measure 200:200:0:0 --measure-bright --dry-run 2>/dev/null || true)"
if grep -q 'crop=400:400:760:340' <<<"$_meas_dry" && grep -q 'f_%05d.pgm' <<<"$_meas_dry" \
   && grep -q 'dark' <<<"$_meas_dry" && grep -q 'bright' <<<"$_measb_dry"; then
  pass "--measure --dry-run prints the PGM command + threshold note (dark/bright)"
else
  fail "--measure --dry-run command was not as expected"
fi
# --probe --dry-run prints the ffprobe command (no ffprobe needed to show it) (issue #31).
_probe_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --probe --dry-run 2>/dev/null || true)"
if grep -q 'ffprobe' <<<"$_probe_dry" && grep -q 'width' <<<"$_probe_dry"; then
  pass "--probe --dry-run prints the ffprobe command"
else
  fail "--probe --dry-run did not print the ffprobe command"
fi
# --palette --dry-run prints the palettegen command (issue #33).
_pal_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --palette --colors 6 --dry-run 2>/dev/null || true)"
if grep -q 'palettegen=max_colors=6' <<<"$_pal_dry"; then
  pass "--palette --dry-run prints the palettegen command"
else
  fail "--palette --dry-run did not print palettegen"
fi
# --ab --dry-run prints the two-input ssim command (issue #35).
nf_tmp2="$(mktemp -d)"; : >"$nf_tmp2/b.mov"
_ab_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --ab "$nf_tmp2/b.mov" --fps 10 --dry-run 2>/dev/null || true)"
if grep -q 'ssim=stats_file=' <<<"$_ab_dry" && grep -q 'fps=10' <<<"$_ab_dry"; then
  pass "--ab --dry-run prints the ssim command"
else
  fail "--ab --dry-run did not print the ssim command"
fi
rm -rf "$nf_tmp2"
# --cadence --dry-run prints the mpdecimate command (issue #37).
_cad_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --cadence --dry-run 2>/dev/null || true)"
if grep -q 'mpdecimate' <<<"$_cad_dry" && grep -q 'showinfo' <<<"$_cad_dry"; then
  pass "--cadence --dry-run prints the mpdecimate command"
else
  fail "--cadence --dry-run did not print mpdecimate"
fi
# --stutter alias resolves to cadence and adds the freezedetect freeze-gap pass (issue #56).
_stut_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --stutter --dry-run 2>/dev/null || true)"
if grep -q 'mpdecimate' <<<"$_stut_dry" && grep -q 'freezedetect' <<<"$_stut_dry"; then
  pass "--stutter --dry-run resolves to cadence + freezedetect"
else
  fail "--stutter --dry-run did not print mpdecimate + freezedetect"
fi
# --pacing --dry-run prints the ffprobe frame-timestamp command (1.2.0).
_pace_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --pacing --dry-run 2>/dev/null || true)"
if grep -q 'ffprobe' <<<"$_pace_dry" && grep -q 'best_effort_timestamp_time' <<<"$_pace_dry" && grep -q 't,interval_ms' <<<"$_pace_dry"; then
  pass "--pacing --dry-run prints the ffprobe frame-timestamp command"
else
  fail "--pacing --dry-run did not print the ffprobe command"
fi
# --stack (1.3.0, #62): --crop is required (early, exit 2); dry-run plans a 1-column tile.
bash "$EXTRACT" --video "$nf_tmp/clip.mov" --stack >/dev/null 2>&1
if [[ $? -eq 2 ]]; then
  pass "--stack without --crop exits 2 (before any install work)"
else
  fail "--stack without --crop did not exit 2"
fi
_stk_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --stack --crop 320:60:0:400 --end 3 --dry-run 2>/dev/null || true)"
if grep -qE 'tile=1x[0-9]+' <<<"$_stk_dry" && grep -q 'crop=320' <<<"$_stk_dry"; then
  pass "--stack --dry-run plans a crop + 1-column tile"
else
  fail "--stack --dry-run did not plan crop/tile=1xN"
fi
# --stack --dry-run with NO --end on an unreadable file: ffprobe fails -> the 48-row fallback
# must plan the command, not die under pipefail (review finding on the initial 1.3.0 code).
_stk_dry2="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --stack --crop 10:10:0:0 --dry-run 2>/dev/null)"; _stk_rc=$?
if [[ $_stk_rc -eq 0 ]] && grep -q 'tile=1x48' <<<"$_stk_dry2"; then
  pass "--stack survives an unprobeable file (48-row fallback, rc 0)"
else
  fail "--stack unprobeable-file path rc=$_stk_rc"
fi
# --check-update (1.3.0, #62): deterministic via VBA_UPDATE_URL + file:// (no network reliance).
_cu_ver="$(python3 -c 'import json;print(json.load(open("plugins/video-bug-analyzer/.claude-plugin/plugin.json"))["version"])')"
_cu_tmp="$(mktemp -d)"
# (a) fetch failure must NOT kill the script under set -euo pipefail — graceful fallback, rc 0.
_cu="$(VBA_UPDATE_URL="file://$_cu_tmp/absent.json" bash "$EXTRACT" --check-update 2>&1)"; _cu_rc=$?
if [[ $_cu_rc -eq 0 ]] && grep -q 'could not reach' <<<"$_cu"; then
  pass "--check-update survives a failed fetch (pipefail) and reports gracefully"
else
  fail "--check-update offline path rc=$_cu_rc output='$_cu'"
fi
# (b) a newer marketplace version -> extraction + comparison + the update command.
printf '{ "version": "99.9.9" }\n' > "$_cu_tmp/new.json"
_cu="$(VBA_UPDATE_URL="file://$_cu_tmp/new.json" bash "$EXTRACT" --check-update 2>&1)"
if grep -q 'marketplace has 99.9.9' <<<"$_cu" && grep -q 'claude plugin update video-bug-analyzer@portka-tools' <<<"$_cu"; then
  pass "--check-update extracts the remote version and advises the update when trailing"
else
  fail "--check-update trailing path output='$_cu'"
fi
# (c) an OLDER marketplace version -> 'ahead', never a downgrade advice (sort -V).
printf '{ "version": "0.0.1" }\n' > "$_cu_tmp/old.json"
_cu="$(VBA_UPDATE_URL="file://$_cu_tmp/old.json" bash "$EXTRACT" --check-update 2>&1)"
if grep -q 'ahead of the marketplace' <<<"$_cu" && ! grep -q 'claude plugin update' <<<"$_cu"; then
  pass "--check-update reports a dev copy as ahead (no downgrade advice)"
else
  fail "--check-update ahead path output='$_cu'"
fi
# (d) equal -> up to date.
printf '{ "version": "%s" }\n' "$_cu_ver" > "$_cu_tmp/same.json"
_cu="$(VBA_UPDATE_URL="file://$_cu_tmp/same.json" bash "$EXTRACT" --check-update 2>&1)"
if grep -q 'up to date' <<<"$_cu"; then
  pass "--check-update reports up to date on an exact match"
else
  fail "--check-update equal path output='$_cu'"
fi
rm -rf "$_cu_tmp"
# --motion --dry-run prints the tblend+signalstats command (issue #39).
_mot_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --motion --fps 12 --dry-run 2>/dev/null || true)"
if grep -q 'tblend=all_mode=difference' <<<"$_mot_dry" && grep -q 'signalstats' <<<"$_mot_dry"; then
  pass "--motion --dry-run prints the tblend+signalstats command"
else
  fail "--motion --dry-run did not print tblend+signalstats"
fi
# --motion --crop --dry-run: --motion now honors --crop, so the crop filter is in the motion chain (#66).
_motc_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --motion --crop 80:40:0:0 --dry-run 2>/dev/null || true)"
if grep -q 'crop=80:40:0:0' <<<"$_motc_dry" && grep -q 'tblend=all_mode=difference' <<<"$_motc_dry"; then
  pass "--motion --crop --dry-run honors --crop (crop filter in the motion chain, #66)"
else
  fail "--motion --crop --dry-run did not include the crop filter"
fi
# --flow --dry-run prints the grayscale-sampling command + honors --crop + caps frames (1.4.0, #69).
_flow_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --flow --crop 120:120:0:0 --dry-run 2>/dev/null || true)"
if grep -q 'format=gray' <<<"$_flow_dry" && grep -q 't,speed,curl,div' <<<"$_flow_dry" \
   && grep -q 'crop=120:120:0:0' <<<"$_flow_dry" && grep -q 'frames:v 200' <<<"$_flow_dry"; then
  pass "--flow --dry-run prints the sampling command, names the CSV, honors --crop, caps frames (#69)"
else
  fail "--flow --dry-run not as expected"
fi
# --occupancy-threshold must be numeric: a non-numeric value exits 2 cleanly (no Python traceback) (#69 review).
bash "$EXTRACT" --video "$nf_tmp/clip.mov" --occupancy --occupancy-threshold abc >/dev/null 2>&1
if [[ $? -eq 2 ]]; then
  pass "--occupancy-threshold rejects a non-numeric value with exit 2 (#69 review)"
else
  fail "--occupancy-threshold did not reject a garbage value with exit 2"
fi
# --occupancy --dry-run prints the threshold-sampling command + CSV header (1.4.0, #69).
_occ_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --occupancy --occupancy-threshold 55 --dry-run 2>/dev/null || true)"
if grep -q 'format=gray' <<<"$_occ_dry" && grep -q 't,coverage_pct,x,y,w,h' <<<"$_occ_dry" && grep -q 'cutoff 55' <<<"$_occ_dry"; then
  pass "--occupancy --dry-run prints the threshold command, CSV header, and the cutoff (#69)"
else
  fail "--occupancy --dry-run not as expected"
fi
# --saturation --dry-run prints the signalstats command (1.0.0).
_sat_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --saturation --dry-run 2>/dev/null || true)"
if grep -q 'signalstats' <<<"$_sat_dry" && ! grep -q 'tblend' <<<"$_sat_dry"; then
  pass "--saturation --dry-run prints the signalstats command"
else
  fail "--saturation --dry-run did not print signalstats"
fi
# --compare-videos --dry-run prints the two-input vstack/tile command (issue #41).
nf_tmp3="$(mktemp -d)"; : >"$nf_tmp3/b.mov"
_cmp_dry="$(bash "$EXTRACT" --compare-videos "$nf_tmp/clip.mov,$nf_tmp3/b.mov" --cols 6 --dry-run 2>/dev/null || true)"
if grep -q 'vstack=inputs=2' <<<"$_cmp_dry" && grep -q 'tile=6x1' <<<"$_cmp_dry"; then
  pass "--compare-videos --dry-run prints the stacked-sheet command"
else
  fail "--compare-videos --dry-run did not print vstack/tile"
fi
rm -rf "$nf_tmp3"
# --intro --dry-run resolves to the first-seconds preset, and explicit flags still win (issue #43).
_intro_dry="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --intro --dry-run 2>/dev/null || true)"
_intro_ovr="$(bash "$EXTRACT" --video "$nf_tmp/clip.mov" --intro --fps 8 --end 3 --dry-run 2>/dev/null || true)"
if grep -q -- '-ss 0' <<<"$_intro_dry" && grep -q -- '-to 2' <<<"$_intro_dry" \
   && grep -q 'fps=12' <<<"$_intro_dry" && grep -q 'tile=' <<<"$_intro_dry" \
   && grep -q 'fps=8' <<<"$_intro_ovr" && grep -q -- '-to 3' <<<"$_intro_ovr"; then
  pass "--intro resolves to the load preset; explicit --fps/--end override it"
else
  fail "--intro preset/override resolution not as expected"
fi
rm -rf "$nf_tmp"
# --version reports the plugin version from plugin.json.
_ver_json="$(python3 -c 'import json;print(json.load(open("plugins/video-bug-analyzer/.claude-plugin/plugin.json"))["version"])')"
if [[ "$(CLAUDE_PLUGIN_ROOT=plugins/video-bug-analyzer bash "$EXTRACT" --version 2>/dev/null)" == "video-bug-analyzer $_ver_json" ]]; then
  pass "--version reports $_ver_json"
else
  fail "--version did not report the plugin.json version"
fi

# --- tab-chord-formatter: format-tab.py -----------------------------------------------
# format-tab.py is python, so the bash -n / shellcheck sections (which glob *.sh) skip it;
# give it its own behavioral section. It does the deterministic cleanup only — section-label
# standardization, HTML-entity decode, blank-line collapse — and must NEVER touch a line's
# internal alignment (that spacing is the chord/lyric/tab columns) and must be idempotent.
section "tab-chord-formatter format-tab.py"
FMT="plugins/tab-chord-formatter/skills/tab-formatting/scripts/format-tab.py"
if [[ ! -f "$FMT" ]]; then
  fail "format-tab.py not found: $FMT"
elif ! command -v python3 >/dev/null 2>&1; then
  skip "python3 not installed (format-tab.py)"
else
  if [[ -x "$FMT" ]]; then pass "format-tab.py is executable"; else fail "format-tab.py not executable (chmod +x)"; fi
  # --help exits 0.
  if python3 "$FMT" --help >/dev/null 2>&1; then
    pass "format-tab.py --help exits 0"
  else
    fail "format-tab.py --help did not exit 0"
  fi
  # Messy input: CRLF, "VERSE 1:" / "[intro]" / "chorus:" labels, HTML entities, an
  # internally-aligned chord/lyric pair, extra blank lines.
  _ftmp="$(mktemp -d)"
  printf 'VERSE 1:\r\nG          C\r\nWell I met &amp; saw you\r\n\r\n\r\n[intro]\r\nchorus:\r\nLa la &#39;hey&#39;\r\n\r\n\r\n' >"$_ftmp/in.txt"
  _out="$(python3 "$FMT" "$_ftmp/in.txt")"
  # Section labels standardized to [Title Case].
  if grep -qx '\[Verse 1\]' <<<"$_out" && grep -qx '\[Intro\]' <<<"$_out" && grep -qx '\[Chorus\]' <<<"$_out"; then
    pass "format-tab.py standardizes section labels (VERSE 1/[intro]/chorus: -> [Verse 1]/[Intro]/[Chorus])"
  else
    fail "format-tab.py did not standardize section labels"
  fi
  # HTML entities decoded.
  if grep -qF "Well I met & saw you" <<<"$_out" && grep -qF "La la 'hey'" <<<"$_out"; then
    pass "format-tab.py decodes HTML entities"
  else
    fail "format-tab.py did not decode HTML entities"
  fi
  # Internal alignment preserved exactly (the chord line's 10 spaces before C).
  if grep -qxF 'G          C' <<<"$_out"; then
    pass "format-tab.py preserves a line's internal alignment"
  else
    fail "format-tab.py mangled internal alignment"
  fi
  # No run of two blank lines remains.
  if grep -Pzq '\n\n\n' <<<"$_out"; then
    fail "format-tab.py left a run of blank lines"
  else
    pass "format-tab.py collapses runs of blank lines"
  fi
  # Idempotent: formatting the output again changes nothing.
  printf '%s\n' "$_out" >"$_ftmp/o1.txt"
  if diff -q <(python3 "$FMT" "$_ftmp/o1.txt") "$_ftmp/o1.txt" >/dev/null 2>&1; then
    pass "format-tab.py is idempotent (format twice == once)"
  else
    fail "format-tab.py is not idempotent"
  fi
  # --- print mode (1.2.0): songbook split, monospace HTML, songs-per-page, dedent, PDF ---
  {
    printf 'Artist A \xe2\x80\x93 Song One\n\nC       G\nla la la\n\n'
    printf 'Artist B \xe2\x80\x93 Song Two\n\n        Am  F\n        indented lyric line\n\n'
    printf 'Artist C \xe2\x80\x93 Song Three\n\nG\nthree\n\n'
    printf 'Artist D \xe2\x80\x93 Song Four\n\nD\nfour\n'
  } > "$_ftmp/book.txt"
  python3 "$FMT" --print --html "$_ftmp/p1.html" "$_ftmp/book.txt" 2>/dev/null
  python3 "$FMT" --print --html "$_ftmp/p2.html" --songs-per-page 2 "$_ftmp/book.txt" 2>/dev/null
  if [[ -f "$_ftmp/p1.html" ]] \
     && [[ "$(grep -c 'class="song"' "$_ftmp/p1.html")" -eq 4 ]] \
     && grep -q 'white-space: pre' "$_ftmp/p1.html" && grep -qi 'Courier New' "$_ftmp/p1.html"; then
    pass "format-tab.py --print --html renders the songbook in a monospace layout"
  else
    fail "format-tab.py --print --html did not render 4 songs / monospace"
  fi
  _p1="$(grep -c 'class="page"' "$_ftmp/p1.html")"; _p2="$(grep -c 'class="page"' "$_ftmp/p2.html")"
  if [[ "$_p1" -eq 4 && "$_p2" -eq 2 ]]; then
    pass "format-tab.py --songs-per-page paginates (4 songs: 1/page=4 pages, 2/page=2)"
  else
    fail "format-tab.py --songs-per-page wrong (1/page=$_p1, 2/page=$_p2)"
  fi
  if grep -q '^indented lyric line' "$_ftmp/p1.html"; then
    pass "format-tab.py --print dedents each song (default on)"
  else
    fail "format-tab.py --print did not dedent the indented song"
  fi
  # 1.10.0 (handoff review): the form-feed songbook separator is documented in three places but the
  # cleanup's rstrip() was eating the lone \f before split_songs ran — a 2-song book rendered as 1.
  printf 'Alpha - One\nline one\n\f\nBeta - Two\nline two\n' > "$_ftmp/ffbook.txt"
  python3 "$FMT" --print --html "$_ftmp/ff.html" "$_ftmp/ffbook.txt" 2>/dev/null
  if [[ "$(grep -c 'class="song"' "$_ftmp/ff.html")" -eq 2 ]]; then
    pass "format-tab.py splits a songbook on a form-feed separator (handoff review)"
  else
    fail "form-feed songbook split broken (got $(grep -c 'class="song"' "$_ftmp/ff.html") songs, want 2)"
  fi
  # ...and the paste-from-web tag strip must NOT eat guitar harmonic notation like <12> (tag names
  # start with a letter), while real HTML still strips.
  _harm="$(printf 'e|--<12>--|\n<b>bold</b>\n' | python3 "$FMT" 2>/dev/null)"
  if grep -q -- '--<12>--' <<<"$_harm" && ! grep -q '<b>' <<<"$_harm"; then
    pass "format-tab.py keeps <12> harmonic notation but strips real HTML tags (handoff review)"
  else
    fail "tag-strip regex wrong (harmonic eaten or HTML kept): $_harm"
  fi
  # --no-dedent opt-out + --mode typo rejection (was a silent print-mode switch).
  python3 "$FMT" --print --no-dedent --html "$_ftmp/nd.html" "$_ftmp/book.txt" 2>/dev/null
  python3 "$FMT" --mode banana "$_ftmp/ffbook.txt" >/dev/null 2>&1; _mdrc=$?
  if grep -q '^        indented lyric line' "$_ftmp/nd.html" && [[ "$_mdrc" -ne 0 ]]; then
    pass "format-tab.py --no-dedent preserves indent; --mode typo errors instead of silently switching"
  else
    fail "--no-dedent/--mode validation wrong (mode rc=$_mdrc)"
  fi
  # PDF e2e — run ONLY against a known-good headless Chromium from a Playwright browsers dir.
  # We deliberately do NOT use any chrome on $PATH: a generic CI runner's browser may not be
  # headless-capable and could hang. `timeout` is a hard backstop on top of the script's own.
  if python3 - <<'PY'
import os, glob, sys
b = os.environ.get("PLAYWRIGHT_BROWSERS_PATH", "")
sys.exit(0 if (b and glob.glob(os.path.join(b, "chromium-*/chrome-linux/chrome"))) else 1)
PY
  then
    if timeout 130 python3 "$FMT" --print --pdf "$_ftmp/book.pdf" "$_ftmp/book.txt" 2>/dev/null \
       && [[ -s "$_ftmp/book.pdf" ]] && head -c4 "$_ftmp/book.pdf" | grep -q 'PDF'; then
      pass "format-tab.py --print --pdf produces a valid PDF"
    else
      fail "format-tab.py --print --pdf did not produce a valid PDF"
    fi
  else
    skip "no Playwright Chromium (format-tab.py --pdf e2e)"
  fi
  rm -rf "$_ftmp"
fi

# --- scripts/publish.sh (community distribution helper) -------------------------------
section "scripts/publish.sh"
PUBLISH="scripts/publish.sh"
if [[ ! -f "$PUBLISH" ]]; then
  skip "no scripts/publish.sh"
else
  if [[ -x "$PUBLISH" ]]; then pass "publish.sh is executable"; else fail "publish.sh not executable (chmod +x)"; fi
  if bash "$PUBLISH" --help >/dev/null 2>&1; then
    pass "publish.sh --help exits 0"
  else
    fail "publish.sh --help did not exit 0"
  fi
  bash "$PUBLISH" --bogus >/dev/null 2>&1; _pub_rc=$?
  if [[ $_pub_rc -eq 2 ]]; then pass "publish.sh rejects unknown args (exit 2)"; else fail "publish.sh exited $_pub_rc on a bad arg (expected 2)"; fi
  # Default plan mode: prints the key sections, references DISTRIBUTION.md, and (crucially) writes
  # nothing / mutates no git state. Capture then match (no live-pipe grep -q under pipefail).
  _pub="$(bash "$PUBLISH" 2>/dev/null || true)"
  if grep -q 'MANUAL steps' <<<"$_pub" \
     && grep -q 'claude.ai/directory/manage' <<<"$_pub" \
     && grep -q 'docs/DISTRIBUTION.md' <<<"$_pub"; then
    pass "publish.sh plan mode prints the automatable + manual checklist"
  else
    fail "publish.sh plan mode missing key sections"
  fi
  # Plan/default mode must not execute writes: no gh/curl mutation should occur without --run. Assert
  # it stays read-only by checking it doesn't claim to have run anything (no 'tests: PASS' line etc.).
  if ! grep -q 'tests: PASS' <<<"$_pub"; then
    pass "publish.sh default mode is a plan (does not execute the gated steps)"
  else
    fail "publish.sh executed gated steps without --run"
  fi
  # The companion playbook exists and names the primary channel.
  if [[ -f docs/DISTRIBUTION.md ]] && grep -q 'claude.ai/directory/manage' docs/DISTRIBUTION.md; then
    pass "docs/DISTRIBUTION.md present with the directory-submission channel"
  else
    fail "docs/DISTRIBUTION.md missing or lacks the submission channel"
  fi
  # 1.17.1: the form the plugins went through in 2026-07 is retired, and the catalog it fed is deprecated.
  # Nothing may send the owner back to it.
  if grep -qE 'clau\.de/plugin-directory-submission|platform\.claude\.com/plugins/submit([^a-z]|$)' \
       <<<"$_pub"$'\n'"$(cat docs/DISTRIBUTION.md RELEASING.md)"; then
    fail "publish.sh / DISTRIBUTION.md / RELEASING.md still point at the retired submission form"
  else
    pass "nothing points at the retired submission form"
  fi
  # Diagnostics (helper-fix): the inline structural gate credits a valid marketplace.json without
  # needing the claude CLI, and --verbose emits an environment/tool report.
  if grep -q 'marketplace.json: valid' <<<"$_pub"; then
    pass "publish.sh structurally validates marketplace.json inline (no claude CLI needed)"
  else
    fail "publish.sh did not run the inline marketplace validation"
  fi
  _pubv="$(bash "$PUBLISH" --verbose 2>&1 || true)"
  if grep -q 'Environment' <<<"$_pubv" && grep -qE 'bash-ver|uname' <<<"$_pubv"; then
    pass "publish.sh --verbose prints an environment/tool report"
  else
    fail "publish.sh --verbose did not print the environment report"
  fi
  if grep -q 'skipped (--skip-tests)' <<<"$(bash "$PUBLISH" --skip-tests 2>&1 || true)"; then
    pass "publish.sh --skip-tests skips the advisory test suite"
  else
    fail "publish.sh --skip-tests did not skip the suite"
  fi
  # verify-live.sh (1.16.1): the post-merge "did the sync actually land" check. Its legs need the
  # network + claude CLI, so the suite pins the offline contract: help names all three legs, and a
  # bad flag is a usage error (2), never a silent pass.
  _vl="scripts/verify-live.sh"
  _vlh="$(bash "$_vl" --help 2>&1 || true)"; _vlrc=0; bash "$_vl" --bogus >/dev/null 2>&1 || _vlrc=$?
  if grep -q 'RAW' <<<"$_vlh" && grep -q 'INSTALL' <<<"$_vlh" && grep -q 'COMMUNITY' <<<"$_vlh" \
     && [[ "$_vlrc" -eq 2 ]]; then
    pass "verify-live.sh documents its three legs and rejects unknown flags (exit 2)"
  else
    fail "verify-live.sh help/usage contract broken (rc=$_vlrc)"
  fi
fi

# --- Summary --------------------------------------------------------------------------
printf '\n\033[1mSummary:\033[0m %d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
if [[ $FAIL -gt 0 ]]; then
  exit 1
fi
exit 0
