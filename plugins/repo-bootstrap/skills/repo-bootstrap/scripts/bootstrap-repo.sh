#!/usr/bin/env bash
#
# bootstrap-repo.sh — set up a repository to use Claude Code plugins from a marketplace.
#
# Writes (or merges into) .claude/settings.json so a marketplace is known and the chosen
# plugins are enabled for everyone who works in the repo on their own computer. Optionally
# drops a GitHub Actions workflow that runs your test script.
#
# Web sessions (claude.ai/code) need one more thing (1.17.1): they never show the trust prompt
# that adding a marketplace takes, so they skip the one a repo names. Add it to your account
# once instead: claude.ai > Plugins > Add > Add marketplace.
#
# Usage:
#   bootstrap-repo.sh [--plugin <name>]... [--marketplace-name <name>]
#                     [--marketplace-repo <owner/repo>] [--ci] [--dir <path>] [--force]
#
# Options:
#   --plugin <name>            Enable plugin <name>@<marketplace-name>. Repeatable. If the
#                              marketplace.json is locatable, unknown names warn (non-fatal).
#   --marketplace-name <name>  Marketplace handle. Default: portka-tools.
#   --marketplace-repo <o/r>   GitHub repo hosting the marketplace.
#                              Default: cportka/claude-plugins.
#   --list                     List known plugin names (if marketplace.json is locatable).
#   --ci                       Also add .github/workflows/validate.yml: runs tests/run-tests.sh and
#                              fails closed if it's missing; read-only token, no persisted
#                              credentials, manually re-runnable (workflow_dispatch).
#   --dir <path>               Target repo root. Default: current directory.
#   --force                    Overwrite the CI workflow if it already exists.
#   --dry-run                  Print the resulting settings.json and planned actions; write nothing.
#   --auto-update              Also set "autoUpdate": true on the marketplace entry so Claude Code
#                              refreshes the catalog on startup. CAVEAT: as of mid-2026 this is
#                              reported to refresh catalog metadata but NOT re-install plugin code
#                              for third-party marketplaces (anthropics/claude-code#61854) — the
#                              reliable way to get a published fix is `claude plugin update <name>`.
#   --portka-standard          Also install the Portka standard setup: a workflow CLAUDE.md (update
#                              main first, branch per change, tests+CI then a PR, merge on green), a
#                              permissions allowlist for the loop it pre-authorizes (git/gh, the test
#                              runner, the GitHub MCP PR/CI tools, web lookups) plus a deny list for
#                              what it forbids (force-push, push to main, tags/releases, admin
#                              merge, disabling workflows), and — for the
#                              repo — an enforced SemVer version sync that BINDS to the repo's
#                              existing version (package.json / pyproject.toml / Cargo.toml / VERSION
#                              / README **Version:**), seeding a bare VERSION 0.1.0 only on a
#                              greenfield repo, plus a basic tests/run-tests.sh and CI to run it.
#   --identity "Name <email>"  Declare the repo's commit identity: written to .claude/commit-identity
#                              (committed) AND applied to this repo's git config right away, so the
#                              bootstrapping session's own commits land as the owner intends; the
#                              SessionStart hook re-applies it every later session. Only when git
#                              config is unset or a noreply@ default — a deliberate identity stays.
#                              Without the flag, --portka-standard seeds the file from the repo's
#                              existing git config user.name/email when set (never from a noreply@
#                              default), and otherwise prints how to declare it.
#   --heal-stop-hook           Replace a STOCK ~/.claude/stop-hook-git-check.sh with the corrected
#                              edition this plugin ships (a .stock.bak backup is kept; a customized
#                              hook is left alone). Standalone — does this one thing and exits.
#                              Needed because nothing installs it automatically: it lives outside
#                              the plugin directory, so it takes an explicit go-ahead. Honors
#                              --dry-run/--print-only and --home. (#126)
#   --scope <user|project|both>  Where --portka-standard writes the CLAUDE.md + permissions:
#                              user = ~/.claude (your machine), project = ./.claude (committed; web
#                              sessions + team), both = default. The version/sync scaffold is always
#                              written to the repo (existing files are never clobbered).
#   --home <path>              Home dir for user-scope writes (default: $HOME). Mainly for testing.
#   --print-only               Write nothing; print .claude/settings.json (and, with
#                              --portka-standard, the CLAUDE.md workflow block) to stdout for you to
#                              create by hand. A human-authored write isn't subject to Claude Code's
#                              auto-mode permission classifier the way an agent write can be (#59).
#   -h, --help                 Show this help.
#
# Examples:
#   bootstrap-repo.sh --plugin video-bug-analyzer --ci
#   bootstrap-repo.sh --plugin video-bug-analyzer --plugin other-plugin
#   bootstrap-repo.sh --plugin video-bug-analyzer --portka-standard   # + Portka standard setup
#   bootstrap-repo.sh --list
#
set -euo pipefail
export LC_ALL=C   # locale-stable numerics (audit: comma-decimal locales break awk/sort/printf)

MARKET_NAME="portka-tools"
MARKET_REPO="cportka/claude-plugins"
PLUGINS=()
ADD_CI=""
DIR="."
FORCE=""
LIST=""   # --list flag
DRY_RUN=""   # --dry-run previews without writing
AUTO_UPDATE=""   # ADDED (1.0.3): --auto-update sets "autoUpdate": true on the marketplace entry
PORTKA_STANDARD=""        # ADDED (1.1.1): install the Portka standard setup (workflow + sync scaffold)
SCOPE=""                  # ADDED (1.1.1): user|project|both for --portka-standard (default: both)
HOME_DIR="${HOME:-}"      # ADDED (1.1.1): home dir for user-scope writes; overridable with --home
HEAL_STOP_HOOK=""         # ADDED (1.15.0): --heal-stop-hook — the consented stop-hook replacement

# An env opt-in must be genuinely ON (1.15.0 review): `-n` treated PORTKA_HEAL_STOP_HOOK=0 as
# consent, so a user disabling it by setting 0/false/no still got the write.
_truthy() { case "${1:-}" in ""|0|false|FALSE|False|no|NO|off|OFF) return 1 ;; *) return 0 ;; esac; }
PRINT_ONLY=""             # ADDED (1.1.2, #59): print settings/CLAUDE.md to stdout for manual creation
IDENTITY=""               # ADDED (1.14.0, #114/user): --identity "Name <email>" -> .claude/commit-identity
_CI_WROTE_VALIDATE=""     # set when THIS run writes validate.yml (so later messages can say so, #114)

# resolve where this script lives, so we can find the marketplace manifest when the
# script is run from a checkout of the marketplace repo.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  awk 'NR==1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"
}

# locate marketplace.json (env override, the target repo, or this repo checkout).
# The override is named VBA_MARKETPLACE_JSON for historical reasons (the video plugin's VBA_* env
# family came first and shares it) — kept as-is for back-compat with existing docs/tests.
locate_marketplace() {
  local c
  for c in \
    "${VBA_MARKETPLACE_JSON:-}" \
    "$DIR/.claude-plugin/marketplace.json"; do
    [[ -n "$c" && -f "$c" ]] && { printf '%s\n' "$c"; return 0; }
  done
  # CHANGED (1.0.3, P2-1): walk upward from this script (bounded) instead of a brittle fixed
  # "../../../../../" — the depth differs between a repo checkout and the installed-plugin cache
  # (.../cache/<marketplace>/<plugin>/<version>/...). Find the nearest enclosing marketplace.json.
  local d="$SCRIPT_DIR" i
  for ((i = 0; i < 8; i++)); do
    [[ -f "$d/.claude-plugin/marketplace.json" ]] && { printf '%s\n' "$d/.claude-plugin/marketplace.json"; return 0; }
    d="$(dirname "$d")"
    [[ "$d" == "/" ]] && break
  done
  return 1
}

# print the plugin names declared in a marketplace.json, one per line.
known_plugin_names() {
  python3 - "$1" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    for p in d.get("plugins", []):
        if p.get("name"):
            print(p["name"])
except Exception:
    pass
PY
}

# Emit an actions/setup-node step for a JS repo (#126): the scaffolded suite runs `node --test`
# via tests/run-tests.sh, so leaving the version to the runner default is an unpinned dependency
# that changes under you (`node --test` semantics moved across 18/20/22). Reads engines.node when
# the manifest declares one, else pins a current LTS. Prints nothing for a non-JS repo.
_setup_node_step() {
  [[ -f "$DIR/package.json" ]] || return 0
  local _nv
  _nv="$(python3 -c '
import json,re,sys
try: d=json.load(open(sys.argv[1]))
except Exception: raise SystemExit
e=(d.get("engines") or {}).get("node") or ""
m=re.search(r"(\d+)", e)
print(m.group(1) if m else "")
' "$DIR/package.json" 2>/dev/null || true)"
  [[ -n "$_nv" ]] || _nv="22"
  printf '      - uses: actions/setup-node@v7\n        with:\n          node-version: "%s"\n' "$_nv"
}

# Detect a repo's version source of truth, echoing "<source>\t<version>" for the first one found
# (package.json, pyproject.toml, Cargo.toml, a bare VERSION, or a README **Version:** line), or
# nothing. Lets --portka-standard bind the sync check to an existing version instead of seeding a
# conflicting bare VERSION on a mature repo (#59).
# NOTE: the GENERATED run-tests.sh scaffold (heredoc further down) carries its own bash
# detect_version with the SAME source-priority order — python3 here (JSON/TOML parsing at
# bootstrap time), pure bash there (the scaffold must run dependency-light in the target repo).
# If you change the priority order, change BOTH.
detect_version() {
  TARGET="$1" python3 <<'PY'
import json, os, re
d = os.environ["TARGET"]
def emit(src, ver):
    ver = (ver or "").strip()
    if ver:
        print(f"{src}\t{ver}")
        raise SystemExit(0)
p = os.path.join(d, "package.json")
if os.path.isfile(p):
    try:
        emit("package.json", json.load(open(p)).get("version"))
    except Exception:
        pass
for fn in ("pyproject.toml", "Cargo.toml"):
    p = os.path.join(d, fn)
    if os.path.isfile(p):
        try:
            txt = open(p, encoding="utf-8", errors="ignore").read()
        except Exception:
            txt = ""
        m = re.search(r'(?m)^\s*version\s*=\s*"([^"]+)"', txt)
        if m:
            emit(fn, m.group(1))
p = os.path.join(d, "VERSION")
if os.path.isfile(p):
    try:
        emit("VERSION", open(p).read())
    except Exception:
        pass
p = os.path.join(d, "README.md")
if os.path.isfile(p):
    try:
        txt = open(p, encoding="utf-8", errors="ignore").read()
    except Exception:
        txt = ""
    m = re.search(r'(?m)^\s*>?\s*\*\*Version:\*\*\s*([0-9][^\s|]*)', txt)
    if m:
        emit("README.md", m.group(1).rstrip(".,;·"))
PY
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --plugin) PLUGINS+=("${2:-}"); shift 2 ;;
    --marketplace-name) MARKET_NAME="${2:-}"; shift 2 ;;
    --marketplace-repo) MARKET_REPO="${2:-}"; shift 2 ;;
    --list)  LIST="1"; shift ;;   # ADDED
    --ci)    ADD_CI="1"; shift ;;
    --dir)   DIR="${2:-}"; shift 2 ;;
    --force) FORCE="1"; shift ;;
    --dry-run) DRY_RUN="1"; shift ;;   # ADDED (1.0.0)
    --auto-update) AUTO_UPDATE="1"; shift ;;   # ADDED (1.0.3): set autoUpdate on the marketplace
    --portka-standard) PORTKA_STANDARD="1"; shift ;;   # ADDED (1.1.1)
    --identity) IDENTITY="${2:-}"; shift 2 ;;          # ADDED (1.14.0): declared commit identity "Name <email>"
    --scope) SCOPE="${2:-}"; shift 2 ;;                # ADDED (1.1.1)
    --home) HOME_DIR="${2:-}"; shift 2 ;;              # ADDED (1.1.1)
    --heal-stop-hook) HEAL_STOP_HOOK=1; shift ;;       # ADDED (1.15.0): consented stop-hook replace
    --print-only) PRINT_ONLY="1"; shift ;;            # ADDED (1.1.2, #59)
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; echo "Run with --help for usage." >&2; exit 2 ;;
  esac
done

# --portka-standard defaults its scope. (CI for the standard is written by the standard block under
# a specific name with collision detection — #59 — not via the generic --ci path.)
if [[ -n "$PORTKA_STANDARD" ]]; then
  SCOPE="${SCOPE:-both}"
  case "$SCOPE" in
    user|project|both) ;;
    *) echo "Error: --scope must be user|project|both (got '$SCOPE')." >&2; exit 2 ;;
  esac
fi

# --heal-stop-hook (1.15.0): the CONSENTED way to replace a stock ~/.claude/stop-hook-git-check.sh.
# The SessionStart hook deliberately no longer does this on its own (it's a write outside the plugin
# directory, and an unattended hook can't ask) — it reports and points here. Standalone: does this
# one thing and exits, so the command you type is exactly the permission you grant.
if [[ -n "$HEAL_STOP_HOOK" ]]; then
  _canon="$SCRIPT_DIR/stop-hook-git-check.sh"
  [[ -f "$_canon" ]] || { echo "Error: corrected stop-hook not found at $_canon" >&2; exit 1; }
  [[ -n "$HOME_DIR" ]] || { echo "Error: no home dir (\$HOME unset and no --home)." >&2; exit 2; }
  # --print-only is a NO-WRITE mode too (1.15.0 review): this block ran before NO_WRITE was
  # computed and gated only on --dry-run, so `--heal-stop-hook --print-only` really overwrote the
  # hook — the opposite of what that flag promises.
  _hsh_nowrite=""; [[ -n "$DRY_RUN" || -n "$PRINT_ONLY" ]] && _hsh_nowrite=1
  _healed=0
  _target="$HOME_DIR/.claude/stop-hook-git-check.sh"
  if [[ -f "$_target" ]] && ! grep -qF 'user.email noreply@anthropic.com' "$_target"; then
    echo "$_target is not the stock hook — left as-is (the corrected edition ships at $_canon)." >&2
  elif [[ -n "$_hsh_nowrite" ]]; then
    if [[ -f "$_target" ]]; then echo "[dry-run] would replace the stock stop-hook at $_target (backup: $_target.stock.bak)"
    else echo "[dry-run] would install the corrected stop-hook at $_target"; fi
  else
    mkdir -p "$(dirname "$_target")"
    _bak_note=""
    # Never clobber an existing .stock.bak with an already-corrected hook (that would destroy the
    # only copy of the original on a second run).
    if [[ -f "$_target" && ! -f "$_target.stock.bak" ]] && cp "$_target" "$_target.stock.bak" 2>/dev/null; then
      _bak_note=" (backup: $_target.stock.bak)"
    elif [[ -f "$_target.stock.bak" ]]; then
      _bak_note=" (existing backup kept: $_target.stock.bak)"
    fi
    if cp "$_canon" "$_target" && chmod +x "$_target"; then
      echo "Installed the corrected stop-hook: ${_target}${_bak_note}"
      _healed=$((_healed + 1))
    fi
  fi
  # The SessionStart hook reports stock hooks in other well-known dirs too; this command only ever
  # touches $HOME_DIR (writing into another account's home is not something a flag should imply).
  # Name any others so the remedy can't silently miss what the hook reported (1.15.0 review).
  for _other in /home/claude/.claude /root/.claude; do
    _oh="$_other/stop-hook-git-check.sh"
    [[ "$_other" == "$HOME_DIR/.claude" ]] && continue
    [[ -f "$_oh" ]] || continue
    grep -qF 'user.email noreply@anthropic.com' "$_oh" 2>/dev/null || continue
    echo "NOTE: a stock stop-hook also exists at $_oh (another account's home) — NOT touched. Re-run with --home ${_other%/.claude} if you intend to heal that one too." >&2
  done
  [[ "$_healed" -gt 0 ]] && echo "It scopes checks to unpushed AND unmerged commits, reads this repo's declared identity, and treats signatures as informational — so GitHub's own squash-merge commits stop being flagged."
  exit 0
fi

# --identity is part of the standard setup (it writes .claude/commit-identity, whose contract the
# managed CLAUDE.md block documents). Without --portka-standard it was silently ignored — no file,
# no validation, and the user believed the identity was declared (review finding). Fail loud, and
# validate the value HERE so even a print-only/dry-run run rejects garbage up front.
if [[ -n "$IDENTITY" ]]; then
  if [[ -z "$PORTKA_STANDARD" ]]; then
    echo "Error: --identity requires --portka-standard (it declares the standard's .claude/commit-identity)." >&2
    exit 2
  fi
  if [[ ! "$IDENTITY" =~ ^[^\<]+\ \<[^@\>]+@[^\>]+\>$ ]]; then
    echo "Error: --identity must look like 'Name <email@host>' (got '$IDENTITY')." >&2
    exit 2
  fi
fi

# --print-only and --dry-run are both no-write modes. Convention for which flag to test:
# helpers that would WRITE gate on $NO_WRITE (either mode must suppress the write); code that
# NARRATES what would happen gates on $DRY_RUN alone, because --print-only wants the file
# CONTENTS on stdout, not "[dry-run] would write..." chatter (handoff review).
NO_WRITE=""
[[ -n "$DRY_RUN" || -n "$PRINT_ONLY" ]] && NO_WRITE="1"

# Portka standard: the git/gh permissions allowlist + the workflow text, defined once so that both
# --print-only (manual mode) and the writing path below emit the same content. ADDED (1.1.2).
# 1.16.1 (#128): the allowlist now covers the WHOLE loop the standard pre-authorizes — the test
# runner, the GitHub MCP PR/CI tools a hosted session drives it with, and web lookups — instead of
# git/gh alone, which left every PR/CI step of an authorized loop prompting. Read-only shell (ls,
# cat, grep, head, tail, wc, diff, read-only git) is NOT listed: Claude Code already runs that
# built-in set without a prompt. Deliberately NOT allowed: interpreters (python3/node) and `gh api`
# (any verb, any endpoint).
STD_PERMS_JSON='["Bash(git status:*)","Bash(git checkout:*)","Bash(git switch:*)","Bash(git pull:*)","Bash(git fetch:*)","Bash(git branch:*)","Bash(git add:*)","Bash(git commit:*)","Bash(git push:*)","Bash(git merge:*)","Bash(git rebase:*)","Bash(git diff:*)","Bash(git log:*)","Bash(git remote prune:*)","Bash(gh pr:*)","Bash(gh run:*)","Bash(gh workflow:*)","Bash(gh issue:*)","Bash(bash tests/run-tests.sh)","Bash(bash tests/run-tests.sh:*)","mcp__github__pull_request_read","mcp__github__create_pull_request","mcp__github__update_pull_request","mcp__github__merge_pull_request","mcp__github__actions_list","mcp__github__actions_get","mcp__github__actions_run_trigger","mcp__github__get_job_logs","mcp__github__issue_read","mcp__github__issue_write","mcp__github__add_issue_comment","WebSearch","WebFetch"]'
# ...and a DENY list for exactly what the standard forbids (#128). Deny beats allow, so the broad
# `git push:*` / `gh pr:*` / `gh workflow:*` above stay safe: a rule's trailing `:*` matches at a
# word boundary, so `git push --force:*` blocks --force but not the --force-with-lease the
# branch-pinned restart needs. Prose alone was the only thing between an agent and these. A deny
# rule matches the command text Claude writes (not `git -C . push …`), so it's a guardrail against
# the usual form, not a security boundary — a `main` ruleset is the real one (hint printed below).
STD_DENY_JSON='["Bash(git push --force:*)","Bash(git push -f:*)","Bash(git push origin main:*)","Bash(git push origin HEAD:main:*)","Bash(git push -u origin main:*)","Bash(git push --tags:*)","Bash(git push origin --tags:*)","Bash(gh release create:*)","Bash(gh pr merge --admin:*)","Bash(gh workflow disable:*)"]'
BEGIN_MARK="<!-- BEGIN portka-standard (managed by repo-bootstrap — edit between the markers, or re-run to refresh) -->"
END_MARK="<!-- END portka-standard -->"
STD_CLAUDE_BLOCK=""
if [[ -n "$PORTKA_STANDARD" ]]; then
  read -r -d '' STD_CLAUDE_BLOCK <<'MD' || true
# Portka standard workflow
<!-- portka-standard-version: __PSV__ -->

**The contract.** Describe a feature, a fix, or a next step — that's the whole request. It is
understood, without being asked, that Claude then runs the loop: **branch fresh from `main` → build
it and test it fully → open the PR → merge it yourself once CI is green → hand back the short PR
link.** The user deletes the branch when satisfied; that deletion is the confirmation the next
round picks up. Two things stay with the user: **releasing** (tags / GitHub Releases) and the
**go/no-go on outward-facing or irreversible production changes**. Commit identity comes from the
committed `.claude/commit-identity` file, applied to git config automatically at session start by
the repo-bootstrap plugin. Everything below is the fine print of that one loop — read it once,
then just talk about the work.

## The loop, step by step

1. **Update `main` first.** Switch to `main` and pull the latest. A previous change's branch being
   gone is the user's confirmation that they saw it (see step 5). (Hosted/branch-pinned session?
   See the situational notes — you skip this checkout and restart the pinned branch instead.)
2. **Branch for everything (in this repo).** Every fix, update, or change goes on a new branch here —
   never commit to `main` directly. If another repo is open in the same session (e.g. a plugin
   marketplace you installed tools from), it is **read-only reference**: do all your branches and PRs
   on *this* repo, never on it.
3. **Tests + CI, then a PR.** Update the relevant tests, keep CI running them, and open a pull
   request (opening it is pre-authorized — see the note below; don't stop at "branch pushed" to
   ask). If the repo has no CI yet, add a basic workflow that runs the test suite — and make it
   **fail closed** (a missing runner is red, not "nothing to validate"), since green means merge.
   Keep checks strict: a strict parser over a forgiving one, dates compared against *now* (not a
   constant year), and test what actually ships (the built/deployed artifact) when it differs from
   the source tree.
4. **Green, then merge.** Wait until every check has **registered and finished** — an empty or
   still-populating check list is *not* green — then merge the PR yourself. Never merge on red or
   before CI completes. The one carve-out is **reversibility, not firstness**: don't auto-merge when
   merging causes something **a revert cannot undo** — a provider or auth cutover, a data migration,
   publishing to a package registry, a coupled multi-service deploy, or anything that emails, charges,
   or notifies real users. Hand those back with the specifics and let the owner call it.
   **A static site deploying for the first time is NOT that** — it is self-contained and revertible, so
   merge it. Same for a first CI run, a first preview environment, and a first Pages publish. "Outward
   facing" alone is not the test; if reverting the commit undoes it, merge on green. In particular a
   greenfield repo's PR #1 is normally just this: merge it, don't hold it for a go/no-go.
   Holding a push so it doesn't cancel an in-flight CI run is fine — say so once; a stop-hook
   flagging those held changes meanwhile is informational.
5. **Hand back a short PR link.** Merged if you were able to, otherwise green and ready for them to
   merge — say which. They delete the branch when satisfied, which step 1 picks up next round.

**Opening the PR and merging are authorized — this file is the "explicit ask."** Some hosted
harnesses default to *"don't open a pull request unless the user explicitly asks for one."* The repo
owner committed this standard, so **its presence is that standing instruction**: open the PR
proactively at step 3 for every change. Then **merge it yourself once CI is green.** Merging happens
through GitHub, not a local push to `main`, so a branch-pin usually doesn't block it — but branch
protection (e.g. a required approving review you can't give as the PR's author), token scope, or org
policy can still refuse a merge on a green PR. So **attempt the merge; if GitHub refuses, hand back
the green PR** and say it's ready — never self-approve, bypass protection, or admin/force-merge
around a refusal.

**Releasing is the user's manual step — don't tag or cut releases.** Merging the PR is *not*
releasing. Prepare the release *in the PR* (bump the version, update `CHANGELOG.md`), but do **not**
create or push a git tag and do **not** run `gh release` / publish a GitHub Release. Hosted/sandbox
environments block tag pushes, so it just fails. After the PR merges, the user tags the release and
cuts it from the GitHub web UI.

## Situational notes (read the one that applies)

- *Repo deploys a site (GitHub Pages)?* Scaffolding the deploy workflow is ordinary work — do it. But
  **Settings → Pages → Source: GitHub Actions is a human-only step** (no API for a typical agent
  toolset), exactly like the default-branch flip below: set up the workflow, then hand the Settings
  step back to the owner explicitly. The first Pages publish is revertible, so it does **not** trip
  step 4's carve-out — merge it on green. **Dot-paths don't ship by default:** `upload-pages-artifact`
  excludes hidden files, so `.well-known/security.txt` silently never publishes. Stage an allowlisted
  `_site/` (not `path: .`, which also ships README/tests/caches), set `include-hidden-files: true`
  (upload-pages-artifact v5; pair with configure-pages v6 / deploy-pages v5), give `pages: write` +
  `id-token: write` to the deploy job only, and test the staged tree. A site that calls a
  third-party host (a newsletter form, an API) can't be exercised from a hosted session until the
  owner allows that domain under the environment's network access — ask for it.
- *Greenfield repo?* If `main` doesn't exist yet, establish it from your first green commit **before
  anything else** — the standard, GitHub Pages' environment protection, and the delete-the-branch
  signal all assume `main` exists and is the repo's **default** branch. Flipping the default is a
  GitHub **Settings-only, human step** (no API for typical agent toolsets): create `main`, push it,
  then hand the default-branch flip back to the owner explicitly.
- *Branch-pinned session?* (e.g. Claude Code on the web) The harness assigns **one** feature branch
  and forbids **pushing directly to `main`** — so skip the `main` checkout and work on that branch.
  Because the name is reused all session, "new branch per change" becomes: after each merge,
  **restart the pinned branch from `origin/main` and prune the stale remote-tracking ref**:
  `git fetch origin main && git checkout -B <pinned> origin/main && git remote prune origin`.
  The prune matters: with "Automatically delete head branches" on, GitHub deletes the merged branch
  server-side but your local `origin/<pinned>` ref lingers — and hosted git-check hooks that diff
  against it will then flag **GitHub's own squash-merge commit** as unverified authorship on every
  turn (a hard false positive; never rewrite it). *Second variant, when the branch is NOT auto-deleted:*
  after the restart your local pinned branch is by construction one merge commit ahead of
  `origin/<pinned>`, so a hook measuring `origin/<branch>..HEAD` reports **"1 unpushed commit"** every
  turn — for work that is already on `origin/main`. Confirm with `git rev-list HEAD --not --remotes
  --count` (0 = nothing is actually unpushed) and **do not push to clear it**: that puts the merge
  commit on a branch whose only remaining job is to be deleted as step 5's confirmation signal. The
  corrected stop-hook this plugin ships gets this right; install it with `bootstrap-repo.sh
  --heal-stop-hook` (the owner's go-ahead — ask once, early). Pruned, the next push is a plain
  `git push -u origin <pinned>` that **recreates** the branch. When the remote branch survives
  merges (auto-delete off), `--force-with-lease` is the **normal** push every round, not an
  exception — it only replaces already-merged history. *Branch-pinned caveat:* with
  a single reused branch name, deletion can't happen mid-session, so step 5's confirmation signal
  only fires **between** sessions — don't wait on it within one.
- *Editing `.claude/settings.json`?* It applies only when this repo is the session's **primary**
  working directory — a second repo attached to the same hosted session is not a configuration
  root, so its allowlist never loads. Make settings edits in their **own commit** and say so: an
  auto-mode classifier can view the next command warily right after a permissions change.
- *Session spanning several repos you own?* These steps are per-repo: give each its own branch and
  PR, keep each repo's tests/`CHANGELOG`/version in its own tree, and **coordinate the merges**
  rather than firing each the instant it's green — a feature split across services should land in
  the order (and at the time) the owner intends. See step 4's production carve-out.

## Reporting feedback on the tools you use

Hit a bug or rough edge in a plugin you installed (or in this standard)? **File it as a GitHub issue
on the marketplace repo the tool came from — `cportka/claude-plugins` — using the "Plugin feedback"
template.** Do **not** open a branch, commit, or PR on that repo: you don't have write access there
and it isn't how feedback is collected.

**In a hosted/web session (the usual case — there is no `gh` there):** file it with your GitHub
tools (an MCP `create_issue` / issue-write tool) or the web UI's **New issue → Plugin feedback**
form. Title `[feedback] <plugin>: <one-line summary>`, label `feedback`, and open the body with the
fields the form would have asked for, since a freeform body can't populate its dropdowns:

```
**Plugin:** <name> · **Version:** <x.y.z> · **Environment:** Claude Code on the web

## What you ran        (exact commands)
## Expected vs actual  (what you predicted, what happened)
## Suggested fix       (concrete, even if partial)
```

**Local CLI, where `gh` exists?** Same thing in one command:

```
gh issue create --repo cportka/claude-plugins --label feedback \
  --title "[feedback] <plugin>: <one-line summary>" \
  --body "What you ran, expected vs. actual, environment, and a concrete suggestion."
```

Keep *this* repo's branches and PRs about *your* code; route tool feedback to the marketplace's
issue tracker, where it gets triaged into a fix and a new version.

## Versioning — SemVer (enforced)

Versions follow [Semantic Versioning](https://semver.org): `MAJOR.MINOR.PATCH` — **MAJOR** for
breaking changes, **MINOR** for backward-compatible features, **PATCH** for backward-compatible
fixes. Keep one source of truth and the other places in agreement, and bump the right part:

- the **version source of truth** — your project manifest (`package.json` / `pyproject.toml` /
  `Cargo.toml`), or a bare `VERSION` file if the repo has no manifest.
- `CHANGELOG.md` — a section for each released version (Keep a Changelog).
- `README.md` — a `**Version:**` line, if you keep one, that matches.

`tests/run-tests.sh` checks the version is valid SemVer and that these agree; CI runs it on every
push/PR, so they can't drift. Pre-1.0 (`0.MINOR.PATCH`) is the "still stabilizing" phase: while you're
at `0.x`, `MINOR` absorbs breaking changes and `PATCH` is fixes — cutting **`1.0.0`** marks the first
stable release (for a library, typically its first registry publish).

## Commit identity

The repo declares its commit identity in the committed **`.claude/commit-identity`** file
(`Name <email>` on the first non-comment line). The repo-bootstrap plugin's SessionStart hook
applies it to git config automatically; if it hasn't (plugin not loaded, fresh clone), set it
**before your first commit**:

```
git config user.name  "<declared name>"
git config user.email "<declared email>"
```

No `.claude/commit-identity` in the repo yet? **Ask the owner** which identity commits should use
(then declare it: `bootstrap-repo.sh --portka-standard --identity "Name <email>"`) — don't guess.
Use that same identity for every automated/agent commit so history stays consistent — don't fall
back to a generic `noreply@` default. Follow any trailer convention the repo names (e.g. a
`Co-authored-by:` line). In hosted/sandbox environments commit **signing** is often unavailable (an
empty signing key or a stub signing program), so commits land unsigned — that's expected: don't force
a signature, and never rewrite already-merged history to "fix" the authorship of GitHub's own
squash-merge commit (committer `noreply@github.com`, reachable from `main`).
**If a hosted git-check hook demands a different committer** (the stock one hardcodes
`noreply@anthropic.com`), the declared identity above still wins: never reset authorship to satisfy
a hook, and never rewrite pushed/merged history — push your work; that empties the hook's range.
The `repo-bootstrap` plugin ships a corrected hook (scoped to unpushed+unmerged commits, reads this
repo's configured identity, treats signatures as informational). It is **not** installed
automatically — replacing a file in `~/.claude` is outside the plugin's own directory, so it takes
your explicit go-ahead: `bootstrap-repo.sh --heal-stop-hook` (a `.stock.bak` backup is kept). The
SessionStart hook only *reports* that the stock hook is present.
MD
  # Stamp the block with the version in which the BLOCK TEXT last changed (standard-version.txt),
  # NOT the plugin version (1.14.1 review finding): the SessionStart hook compares a repo's stamp
  # against the same file to flag a stale standard, so tying it to plugin.json would make every
  # unrelated plugin fix nag every bootstrapped repo to commit a stamp-only refresh. Pre-1.14 repos
  # (no stamp at all) still get flagged — they carry standards that never learned the prune/identity
  # fixes, which is exactly why authorship problems kept recurring.
  # `|| true` matters under set -euo pipefail: a vendored/relocated copy of this script has no
  # plugin tree at the fallback path, and the read's failure would otherwise silently abort the
  # whole run right here (earlier review finding) — the 'unknown' stamp exists for exactly that case.
  _psv="$(grep -v '^[[:space:]]*#' "${CLAUDE_PLUGIN_ROOT:-$SCRIPT_DIR/../../..}/skills/repo-bootstrap/standard-version.txt" 2>/dev/null \
    | tr -d '[:space:]' | head -n1 || true)"
  STD_CLAUDE_BLOCK="${STD_CLAUDE_BLOCK//__PSV__/${_psv:-unknown}}"
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "Error: python3 is required (used to safely merge JSON)." >&2
  exit 1
fi

# --list known plugins, then exit.
if [[ -n "$LIST" ]]; then
  if _mj="$(locate_marketplace)"; then
    echo "Known plugins in $MARKET_NAME ($_mj):"
    known_plugin_names "$_mj" | sed 's/^/  /'
  else
    echo "Could not locate marketplace.json (run from the marketplace repo or set VBA_MARKETPLACE_JSON)." >&2
    exit 1
  fi
  exit 0
fi

if [[ ! -d "$DIR" ]]; then
  echo "Error: target dir not found: $DIR" >&2
  exit 1
fi

# --portka-standard always enables the repo-bootstrap plugin itself (1.14.0, user directive): its
# SessionStart hook is what applies the declared commit identity, heals a stock stop-hook, and flags
# a stale standard block — none of which reach a repo whose settings only enable OTHER plugins.
# That gap is why 1.13.0's authorship fixes never arrived in pre-1.13 repos.
if [[ -n "$PORTKA_STANDARD" ]]; then
  _has_rb=""
  for _p in ${PLUGINS[@]+"${PLUGINS[@]}"}; do [[ "$_p" == "repo-bootstrap" ]] && _has_rb=1; done
  [[ -z "$_has_rb" ]] && PLUGINS+=("repo-bootstrap")
fi

# warn (non-fatal) about --plugin names that aren't in the marketplace, when we can
# see it. A user may legitimately bootstrap before a plugin exists locally, so don't fail.
if [[ ${#PLUGINS[@]} -gt 0 ]] && _mj="$(locate_marketplace)"; then
  # while-read, not mapfile: macOS system bash is 3.2 and mapfile is bash 4+ — this was the
  # script's only bash-4 construct, and it killed --plugin runs mid-script there (handoff review).
  _known=()
  while IFS= read -r _kn; do _known+=("$_kn"); done < <(known_plugin_names "$_mj")
  for _p in "${PLUGINS[@]}"; do
    _hit=0
    for _k in "${_known[@]:-}"; do [[ "$_p" == "$_k" ]] && { _hit=1; break; }; done
    [[ "$_hit" -eq 1 ]] || echo "warning: '$_p' is not a known $MARKET_NAME plugin (continuing anyway)." >&2
  done
fi

SETTINGS_DIR="$DIR/.claude"
SETTINGS="$SETTINGS_DIR/settings.json"

# --print-only: emit the file(s) for the user to create by hand (a human write isn't gated by
# Claude Code's auto-mode classifier the way an agent write can be — #59), then exit without writing.
if [[ -n "$PRINT_ONLY" ]]; then
  echo "# Portka manual setup — create the file(s) below by hand (nothing was written)."
  echo ""
  echo "===== .claude/settings.json ====="
  SETTINGS="$SETTINGS" MARKET_NAME="$MARKET_NAME" MARKET_REPO="$MARKET_REPO" \
  AUTO_UPDATE="$AUTO_UPDATE" PLUGINS_CSV="$(IFS=,; echo "${PLUGINS[*]:-}")" \
  PERMS="$([[ -n "$PORTKA_STANDARD" ]] && printf '%s' "$STD_PERMS_JSON" || printf '[]')" \
  DENIES="$([[ -n "$PORTKA_STANDARD" ]] && printf '%s' "$STD_DENY_JSON" || printf '[]')" \
  python3 <<'PY'
import json, os
settings = os.environ["SETTINGS"]
name = os.environ["MARKET_NAME"]
repo = os.environ["MARKET_REPO"]
plugins = [p for p in os.environ.get("PLUGINS_CSV", "").split(",") if p]
auto = bool(os.environ.get("AUTO_UPDATE"))
perms = json.loads(os.environ.get("PERMS", "[]"))
denies = json.loads(os.environ.get("DENIES", "[]"))
data = {}
if os.path.exists(settings):
    try:
        data = json.load(open(settings))
    except json.JSONDecodeError:
        data = {}
entry = data.setdefault("extraKnownMarketplaces", {}).setdefault(name, {})
entry["source"] = {"source": "github", "repo": repo}
if auto:
    entry["autoUpdate"] = True
enabled = data.setdefault("enabledPlugins", {})
for p in plugins:
    enabled[f"{p}@{name}"] = True
if perms:
    allow = data.setdefault("permissions", {}).setdefault("allow", [])
    for r in perms:
        if r not in allow:
            allow.append(r)
if denies:
    deny = data.setdefault("permissions", {}).setdefault("deny", [])
    for r in denies:
        if r not in deny:
            deny.append(r)
print(json.dumps(data, indent=2))
PY
  if [[ -n "$PORTKA_STANDARD" ]]; then
    echo ""
    echo "===== .claude/CLAUDE.md (append this block) ====="
    printf '%s\n%s\n%s\n' "$BEGIN_MARK" "$STD_CLAUDE_BLOCK" "$END_MARK"
    # The block above references the committed .claude/commit-identity — print it too (review
    # finding: with --identity the value otherwise appeared NOWHERE in print-only output, so the
    # hand-created contract pointed at a file the user was never given).
    if [[ -n "$IDENTITY" ]]; then
      echo ""
      echo "===== .claude/commit-identity ====="
      echo "# Commit identity for this repo (Portka standard) — applied to git config at session start."
      echo "$IDENTITY"
    fi
  fi
  echo ""
  echo "Create the file(s) above by hand (or have the user paste them) and commit them — a"
  echo "human-authored write isn't subject to the auto-mode classifier that can refuse an"
  echo "agent-written .claude/settings.json. The version/sync scaffold is not classifier-gated;"
  echo "re-run without --print-only to write it."
  exit 0
fi

[[ -n "$NO_WRITE" ]] || mkdir -p "$SETTINGS_DIR"   # no writes in --dry-run / --print-only

# Merge the marketplace + enabled plugins into .claude/settings.json without clobbering
# any keys that are already there. python3 does the JSON read/merge/write safely.
# under --dry-run, print the merged result instead of writing it.
SETTINGS="$SETTINGS" MARKET_NAME="$MARKET_NAME" MARKET_REPO="$MARKET_REPO" \
DRY_RUN="$DRY_RUN" AUTO_UPDATE="$AUTO_UPDATE" \
PLUGINS_CSV="$(IFS=,; echo "${PLUGINS[*]:-}")" \
python3 <<'PY'
import json, os

settings = os.environ["SETTINGS"]
name = os.environ["MARKET_NAME"]
repo = os.environ["MARKET_REPO"]
dry = bool(os.environ.get("DRY_RUN"))
auto_update = bool(os.environ.get("AUTO_UPDATE"))
plugins = [p for p in os.environ.get("PLUGINS_CSV", "").split(",") if p]

data = {}
if os.path.exists(settings):
    with open(settings) as fh:
        try:
            data = json.load(fh)
        except json.JSONDecodeError:
            raise SystemExit(
                f"Error: {settings} exists but is not valid JSON; fix or remove it first."
            )

markets = data.setdefault("extraKnownMarketplaces", {})
# Merge into any existing entry so other keys (incl. a user-set autoUpdate) survive (P1-1).
entry = markets.setdefault(name, {})
entry["source"] = {"source": "github", "repo": repo}
if auto_update:                      # only set when --auto-update is passed; never clobber otherwise
    entry["autoUpdate"] = True

enabled = data.setdefault("enabledPlugins", {})
for p in plugins:
    enabled[f"{p}@{name}"] = True

if dry:
    print(f"[dry-run] would write {settings} as:")
    print(json.dumps(data, indent=2))
else:
    with open(settings, "w") as fh:
        json.dump(data, fh, indent=2)
        fh.write("\n")
    print(f"Wrote {settings}: marketplace '{name}' -> {repo}; enabled {len(plugins)} plugin(s).")
PY

if [[ -n "$ADD_CI" && -n "$DRY_RUN" ]]; then
  if [[ -f "$DIR/.github/workflows/validate.yml" && -z "$FORCE" ]]; then
    echo "[dry-run] $DIR/.github/workflows/validate.yml already exists — would leave it as-is (use --force to overwrite)"
  else
    echo "[dry-run] would write $DIR/.github/workflows/validate.yml (runs tests/run-tests.sh)"
  fi
elif [[ -n "$ADD_CI" ]]; then
  WF_DIR="$DIR/.github/workflows"
  WF="$WF_DIR/validate.yml"
  mkdir -p "$WF_DIR"
  if [[ -f "$WF" && -z "$FORCE" ]]; then
    echo "CI workflow already exists (use --force to overwrite): $WF" >&2
  else
    _CI_WROTE_VALIDATE=1   # so --portka-standard's CI-collision message can say "the one above" (#114)
    cat > "$WF" <<'YAML'
name: validate

on:
  # push is restricted to main so a commit on a branch WITH an open PR doesn't run this workflow
  # twice (once for push, once for pull_request) — same coverage, half the Actions minutes (#126).
  push:
    branches: [main]
  pull_request:
  # Re-run a run lost to a GitHub incident (or one whose checks never registered) by hand.
  workflow_dispatch:

# Least privilege (#128): the suite only reads the checkout. Without this block the job token gets
# the repo's default (often write) scope while repo-controlled scripts run.
permissions:
  contents: read

jobs:
  validate:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7   # v5+ run on Node 24; v4 is a Node 20 action (#128)
        with:
          persist-credentials: false  # don't leave the token in .git/config for repo scripts
__SETUP_NODE__      # Fail CLOSED (#128): the standard merges on green, so a PR that renames or deletes the runner
      # must go red — the old skip-when-missing fallback turned that PR green, and green merges.
      - name: Run tests
        run: bash tests/run-tests.sh
YAML
    # Fill in (or strip) the Node setup step now that the file exists (#126).
    # shellcheck disable=SC2016  # single quotes are deliberate: this is Python source, not shell.
    SN="$(_setup_node_step)" python3 -c '
import os, sys
p = sys.argv[1]
# READ first, THEN write: open(p,"w") truncates immediately, so doing it inline would blank the
# file before the read ever ran (caught in testing — it produced an empty workflow).
src = open(p).read()
sn = os.environ.get("SN", "")
# $(...) strips the trailing newline, which would weld the next step onto node-version.
if sn and not sn.endswith("\n"):
    sn += "\n"
open(p, "w").write(src.replace("__SETUP_NODE__", sn))
' "$WF"
    echo "Wrote $WF"
    # It fails CLOSED now (#128), so say so when there's nothing for it to run yet.
    if [[ ! -f "$DIR/tests/run-tests.sh" && -z "$PORTKA_STANDARD" ]]; then
      echo "NOTE: no tests/run-tests.sh yet — validate.yml fails closed (red) until you add one (--portka-standard seeds it)." >&2
    fi
  fi
fi

# ----------------------------------------------------------------------------------------
# Portka standard setup (--portka-standard): a workflow CLAUDE.md + a git/gh permissions
# allowlist (user and/or project scope), plus an enforced SemVer version sync bound to the repo's
# existing version source (a manifest, or a bare VERSION on a greenfield repo). ADDED (1.1.1);
# native-version binding + collision-aware CI in 1.1.2 (#59).
# ----------------------------------------------------------------------------------------
if [[ -n "$PORTKA_STANDARD" ]]; then
  WANT_USER=""; WANT_PROJECT=""
  case "$SCOPE" in
    user) WANT_USER="1" ;;
    project) WANT_PROJECT="1" ;;
    both) WANT_USER="1"; WANT_PROJECT="1" ;;
  esac

  # Default-branch normalization (1.9.0, kevin-website; rewritten 1.14.0, #114): the standard
  # assumes `main`. Rename only when it can't break anything (unborn branch, or local-only with no
  # existing main). Crucially (#114): when origin/main ALREADY EXISTS, being on another branch is
  # the NORMAL branch-pinned/feature state — the old "fix" recipe (rename the branch, push main,
  # delete the old branch) would have an agent pushing directly to main and deleting its own pinned
  # session branch. Print the branch-pinned guidance instead; the rename recipe is reserved for the
  # true greenfield-flip case (a remote with no main anywhere). Dry-run resolves the SAME conditions
  # and prints the one outcome that would actually happen (#114 con 3).
  if git -C "$DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    _cur_branch="$(git -C "$DIR" symbolic-ref --short HEAD 2>/dev/null || true)"
    if [[ -n "$_cur_branch" && "$_cur_branch" != "main" ]]; then
      # main "exists" if any local head or ANY remote's tracking ref has it (review finding: an
      # `upstream`-named remote or a fork layout must not fall into the rename recipe).
      _main_exists=""
      if git -C "$DIR" rev-parse --verify -q refs/heads/main >/dev/null 2>&1 \
         || [[ -n "$(git -C "$DIR" for-each-ref 'refs/remotes/*/main' 2>/dev/null)" ]]; then
        _main_exists=1
      fi
      _has_remote=""; [[ -n "$(git -C "$DIR" remote 2>/dev/null)" ]] && _has_remote=1
      _is_unborn=""; git -C "$DIR" rev-parse --verify -q HEAD >/dev/null 2>&1 || _is_unborn=1
      # ORDER MATTERS (review finding): main-exists is checked FIRST — an unborn ORPHAN branch in
      # a repo that already has main (git checkout --orphan gh-pages) is a deliberate state; the
      # old order re-pointed HEAD onto main, losing the orphan and mislabeling it "renamed".
      if [[ -n "$_main_exists" ]]; then
        if [[ -n "$_is_unborn" ]]; then
          echo "NOTE: you're on the unborn branch '$_cur_branch' while 'main' exists — an orphan branch (e.g. gh-pages) is usually deliberate; leaving it alone." >&2
        else
          # A pinned/feature branch, not a repo that needs normalizing.
          echo "NOTE: 'main' exists; you're on '$_cur_branch' (a pinned/feature branch — normal for a hosted session)." >&2
          echo "      The standard's branch-pinned flow applies: work HERE, open the PR, merge on green. No rename needed." >&2
        fi
      elif [[ -n "$_is_unborn" ]]; then
        if [[ -n "$NO_WRITE" ]]; then
          echo "[dry-run] repo is on the unborn branch '$_cur_branch' — would rename it to 'main'"
        else
          git -C "$DIR" symbolic-ref HEAD refs/heads/main
          echo "Renamed the unborn branch '$_cur_branch' -> 'main' (the standard's default branch)."
        fi
      elif [[ -z "$_has_remote" ]]; then
        if [[ -n "$NO_WRITE" ]]; then
          echo "[dry-run] local-only repo on '$_cur_branch' with no 'main' — would rename it to 'main'"
        else
          git -C "$DIR" branch -m "$_cur_branch" main
          echo "Renamed local branch '$_cur_branch' -> 'main' (the standard's default branch; no remote yet)."
        fi
      else
        # A remote exists but no main is VISIBLE locally: usually the greenfield default-flip case
        # — but a single-branch/partial clone can hide a server-side main, so the printed recipe
        # leads with the authoritative remote check (review finding) instead of trusting local refs.
        echo "NOTE: this repo is on '$_cur_branch', but the Portka standard workflow assumes 'main' (none visible locally)." >&2
        echo "      Fix (safe order — step 1 guards against a server-side main a narrow clone can't see):" >&2
        echo "        git ls-remote --exit-code origin main  # SUCCEEDS => main exists remotely: SKIP the rename, work on this branch and PR into main" >&2
        echo "        git branch -m $_cur_branch main && git push -u origin main" >&2
        echo "        gh repo edit --default-branch main   # or GitHub Settings -> General -> Default branch" >&2
        echo "        git push origin --delete $_cur_branch  # after the default flips" >&2
      fi
    fi
  else
    echo "NOTE: $DIR isn't a git repo yet — init it with 'git init -b main' (the standard assumes 'main')." >&2
  fi

  # STD_PERMS_JSON, STD_CLAUDE_BLOCK, BEGIN_MARK and END_MARK are defined once near the top (so
  # --print-only can reuse the same content); this block just writes them.

  # write/refresh the managed CLAUDE.md block at a path (idempotent, dry-run aware).
  write_claude_md() {
    local path="$1"
    if [[ -n "$DRY_RUN" ]]; then
      echo "[dry-run] would write the Portka workflow block into $path"
      return 0
    fi
    mkdir -p "$(dirname "$path")"
    CLAUDE_PATH="$path" BEGIN_MARK="$BEGIN_MARK" END_MARK="$END_MARK" BLOCK="$STD_CLAUDE_BLOCK" \
    python3 <<'PY'
import os
path = os.environ["CLAUDE_PATH"]
begin, end = os.environ["BEGIN_MARK"], os.environ["END_MARK"]
block = os.environ["BLOCK"].rstrip("\n")
section = f"{begin}\n{block}\n{end}"
existing = ""
if os.path.exists(path):
    with open(path) as fh:
        existing = fh.read()
if begin in existing and end in existing:
    pre = existing.split(begin)[0]
    post = existing.split(end, 1)[1]
    out = f"{pre}{section}{post}"
else:
    if existing and not existing.endswith("\n"):
        existing += "\n"
    if existing and not existing.endswith("\n\n"):
        existing += "\n"
    out = f"{existing}{section}\n"
with open(path, "w") as fh:
    fh.write(out)
print(f"Wrote Portka workflow block -> {path}")
PY
  }

  # merge the standard permissions.allow into a settings.json (never clobber other keys).
  merge_perms() {
    local path="$1"
    [[ -n "$DRY_RUN" ]] || mkdir -p "$(dirname "$path")"
    SETTINGS="$path" PERMS="$STD_PERMS_JSON" DENIES="$STD_DENY_JSON" DRY_RUN="$DRY_RUN" python3 <<'PY'
import json, os
path = os.environ["SETTINGS"]
perms = json.loads(os.environ["PERMS"])
denies = json.loads(os.environ["DENIES"])
dry = bool(os.environ.get("DRY_RUN"))
data = {}
if os.path.exists(path):
    with open(path) as fh:
        try:
            data = json.load(fh)
        except json.JSONDecodeError:
            raise SystemExit(f"Error: {path} exists but is not valid JSON; fix or remove it first.")
allow = data.setdefault("permissions", {}).setdefault("allow", [])
added = [r for r in perms if r not in allow]
allow.extend(added)
# Merge deny the same append-only way (#128) — a refresh never drops a rule the owner added.
deny = data["permissions"].setdefault("deny", [])
denied = [r for r in denies if r not in deny]
deny.extend(denied)
if dry:
    # List the rules, don't just count them (1.14.1, #117): the dry-run prints the full
    # settings.json it would write, so a bare count made the permissions half of the preview
    # the one thing you couldn't actually review before committing it.
    print(f"[dry-run] would add {len(added)} permission rule(s) to {path}")
    for r in added:
        print(f"[dry-run]   + {r}")
    print(f"[dry-run] would add {len(denied)} deny rule(s) to {path}")
    for r in denied:
        print(f"[dry-run]   - {r}")
else:
    with open(path, "w") as fh:
        json.dump(data, fh, indent=2)
        fh.write("\n")
    print(f"Updated {path}: +{len(added)} permission rule(s) (allow), +{len(denied)} (deny).")
PY
  }

  # seed a content file only if absent — never clobber existing prose/history. content on stdin.
  seed_if_absent() {
    local path="$1" desc="$2" content
    content="$(cat)"
    if [[ -e "$path" ]]; then
      echo "exists, leaving as-is: $path" >&2
      return 0
    fi
    if [[ -n "$DRY_RUN" ]]; then
      echo "[dry-run] would write $path ($desc)"
      return 0
    fi
    mkdir -p "$(dirname "$path")"
    printf '%s\n' "$content" > "$path"
    echo "Wrote $path"
  }

  # User scope: ~/.claude/CLAUDE.md + ~/.claude/settings.json (your machine; persists locally).
  if [[ -n "$WANT_USER" ]]; then
    if [[ -z "$HOME_DIR" ]]; then
      echo "warning: no home dir (\$HOME unset and no --home); skipping user-scope writes." >&2
    else
      write_claude_md "$HOME_DIR/.claude/CLAUDE.md"
      merge_perms "$HOME_DIR/.claude/settings.json"
      # Corrected stop-hook (1.13.0, #98/#109): the STOCK hosted Stop hook false-flags GitHub's own
      # squash-merge commits (via a stale origin/<branch> ref) and demands a hardcoded
      # noreply@anthropic.com identity — both wrong under the standard. Install the corrected
      # edition (scoped to unpushed+unmerged; declared identity; signatures informational): replace
      # a recognizably-STOCK hook (backup kept) or install fresh if absent; leave a custom one alone.
      # Registration is the harness's side — hosted envs already invoke this path as a Stop hook.
      # CONSENT (1.15.0 review): --portka-standard defaults to --scope both, so this ran on the
      # canonical invocation and replaced a file outside the plugin directory with NO dedicated
      # flag — contradicting SECURITY.md's "never automatically". Writing the stop-hook now needs
      # the same explicit consent the SessionStart hook requires: --heal-stop-hook (or
      # PORTKA_HEAL_STOP_HOOK=1). Without it we say what we found and what would fix it.
      _canon_hook="$SCRIPT_DIR/stop-hook-git-check.sh"
      _user_hook="$HOME_DIR/.claude/stop-hook-git-check.sh"
      if [[ -f "$_canon_hook" ]]; then
        _hook_consent=""
        _truthy "${PORTKA_HEAL_STOP_HOOK:-}" && _hook_consent=1
        if [[ -z "$_hook_consent" ]]; then
          if [[ -f "$_user_hook" ]] && grep -qF 'user.email noreply@anthropic.com' "$_user_hook"; then
            echo "NOTE: the STOCK stop-hook is installed at $_user_hook — it false-flags GitHub's squash-merge commits every turn. Replacing it is a write outside this plugin, so it needs your explicit go-ahead: re-run with --heal-stop-hook (backup kept)." >&2
          elif [[ ! -f "$_user_hook" ]]; then
            echo "NOTE: no stop-hook at $_user_hook. The corrected edition ships at $_canon_hook — install it with --heal-stop-hook if your harness registers a Stop hook there." >&2
          fi
        elif [[ -n "$DRY_RUN" ]]; then
          if [[ -f "$_user_hook" ]] && grep -qF 'user.email noreply@anthropic.com' "$_user_hook"; then
            echo "[dry-run] $_user_hook is the stock hook — would replace it with the corrected edition (backup kept)"
          elif [[ -f "$_user_hook" ]]; then
            echo "[dry-run] $_user_hook exists and is not the stock hook — would leave it as-is"
          else
            echo "[dry-run] would install the corrected stop-hook at $_user_hook"
          fi
        elif [[ -f "$_user_hook" ]] && grep -qF 'user.email noreply@anthropic.com' "$_user_hook"; then
          cp "$_user_hook" "$_user_hook.stock.bak" 2>/dev/null || true
          cp "$_canon_hook" "$_user_hook" && chmod +x "$_user_hook" \
            && echo "Replaced the stock stop-hook with the corrected edition: $_user_hook (backup: $_user_hook.stock.bak)"
        elif [[ ! -f "$_user_hook" ]]; then
          mkdir -p "$HOME_DIR/.claude"
          cp "$_canon_hook" "$_user_hook" && chmod +x "$_user_hook" \
            && echo "Installed the corrected stop-hook: $_user_hook (inert until your harness registers a Stop hook at that path)"
        else
          echo "stop-hook at $_user_hook is not the stock version — left as-is (the corrected edition ships at $_canon_hook)" >&2
        fi
      fi
    fi
  fi

  # Project scope: ./.claude/CLAUDE.md + ./.claude/settings.json (committed; web sessions + team).
  if [[ -n "$WANT_PROJECT" ]]; then
    write_claude_md "$DIR/.claude/CLAUDE.md"
    merge_perms "$DIR/.claude/settings.json"
    # Two facts the settings file can't fix on its own (#128) — said once, on stderr:
    # 1) project settings load from the session's PRIMARY working directory only; a second repo
    #    attached to the same hosted session is an additional directory, not a configuration root,
    #    so its allowlist never applies (the owner saw a prompt per loop step because of this).
    # 2) the deny list is a guardrail on the command text, not a boundary; a `main` ruleset is.
    {
      echo "NOTE: .claude/settings.json applies only when this repo is the session's primary working directory — attach just this repo to a hosted session (or use Auto mode) or its allowlist won't take effect."
      echo "HINT: for a hard stop on direct pushes, add a 'main' ruleset (Settings → Rules → Rulesets: require a pull request, 0 approvals, require the CI check). The agent can still merge its own green PR."
    } >&2
  fi
  # SECURITY.md / security.txt pointing at GitHub's private advisory form dead-ends unless private
  # vulnerability reporting is enabled — it's OFF by default on new repos (#128).
  if grep -qs 'security/advisories/new' "$DIR/SECURITY.md" "$DIR/.well-known/security.txt" 2>/dev/null; then
    echo "HINT: your security contact links to …/security/advisories/new — make sure private vulnerability reporting is enabled (Settings → Code security), or that link offers reporters nothing." >&2
  fi

  # Repo scaffold: bind the version sync to the repo's existing source of truth (#59) — a project
  # manifest if present, else a bare VERSION — and enforce it with a basic test runner. Always
  # Declared commit identity (1.14.0, user directive): a committed, MACHINE-READABLE
  # .claude/commit-identity ("Name <email>") is the contract's identity source — applied to git
  # config by THIS run (1.14.1, #116) and re-applied by the plugin's SessionStart hook every later
  # session, so agent commits land as the owner intends with zero manual setup in any session, and
  # the corrected stop-hook reads the same config.
  # Precedence: an explicit --identity always writes; else an existing file is kept; else seed from
  # the repo's own git config (never a noreply@ harness default); else say how to declare it.
  _idfile="$DIR/.claude/commit-identity"
  _write_identity() {  # $1 = "Name <email>", $2 = provenance note
    if [[ -n "$DRY_RUN" ]]; then
      echo "[dry-run] would write $_idfile: $1  ($2)"
    else
      mkdir -p "$DIR/.claude"
      { echo "# Commit identity for this repo (Portka standard) — applied to git config at session start."
        echo "$1"; } > "$_idfile"
      echo "Wrote $_idfile: $1  ($2)"
    fi
  }
  _active_identity=""       # the declaration this run ends up with (applied to git config below)
  if [[ -n "$IDENTITY" ]]; then
    _write_identity "$IDENTITY" "--identity"   # value already validated at argparse (exit 2 there)
    _active_identity="$IDENTITY"
  elif [[ -f "$_idfile" ]]; then
    # `|| true`: under `set -euo pipefail` a STANDALONE assignment propagates the pipeline's
    # status, so a comment-only/empty declaration (grep exits 1) or a SIGPIPE from `head` would
    # abort the whole run right here, leaving the repo half-bootstrapped with no scaffold or CI
    # (review finding — the same hazard already documented for the `_psv` read).
    _active_identity="$(grep -v '^[[:space:]]*#' "$_idfile" | grep -v '^[[:space:]]*$' | head -1 | tr -d '\r' || true)"
    if [[ -n "$_active_identity" ]]; then
      echo "commit identity already declared: $_active_identity ($_idfile — pass --identity to change)"
    else
      echo "NOTE: $_idfile has no declaration line (comment-only/empty) — add 'Name <email>' or re-run with --identity \"Name <email>\"." >&2
    fi
  else
    _cfg_name="$(git -C "$DIR" config user.name 2>/dev/null || true)"
    _cfg_email="$(git -C "$DIR" config user.email 2>/dev/null || true)"
    if [[ -n "$_cfg_name" && -n "$_cfg_email" && "$_cfg_email" != noreply@* ]]; then
      _write_identity "$_cfg_name <$_cfg_email>" "seeded from this repo's git config"
    else
      echo "NOTE: no commit identity declared — run again with --identity \"Name <email>\" (writes .claude/commit-identity, which sessions auto-apply)." >&2
    fi
  fi

  # Apply the declaration to git config RIGHT NOW (1.14.1, #116) — not only at the next session
  # start. The SessionStart hook can't help the very run that declares the identity, and that run
  # is usually the one whose first commits land (a fresh bootstrap in a hosted session). Same rule
  # as the hook: only when git config is unset or a harness `noreply@` default, so a deliberate
  # identity is never clobbered.
  # `--show-toplevel` must EQUAL $DIR, not merely contain it (review finding): `--is-inside-work-tree`
  # is true for any subdirectory, so bootstrapping `repo/sub` would have written the ENCLOSING repo's
  # config — silently re-identifying a parent project the declaration doesn't belong to.
  _dir_top="$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null || true)"
  _dir_abs="$( { cd "$DIR" && pwd -P; } 2>/dev/null || true )"
  if [[ -n "$_active_identity" && -n "$_dir_top" && "$_dir_top" == "$_dir_abs" ]]; then
    _cur_email="$(git -C "$DIR" config user.email 2>/dev/null || true)"
    _an="${_active_identity%% <*}"
    _ae="$(printf '%s' "$_active_identity" | sed -n 's/.*<\([^>]*\)>.*/\1/p')"
    if [[ -z "$_cur_email" || "$_cur_email" == noreply@* ]] \
       && [[ -n "$_an" && -n "$_ae" && "$_an" != *"<"* ]]; then
      if [[ -n "$NO_WRITE" ]]; then
        echo "[dry-run] would also apply it to this repo's git config now (user.email is currently ${_cur_email:-unset})"
      elif git -C "$DIR" config user.name "$_an" 2>/dev/null \
           && git -C "$DIR" config user.email "$_ae" 2>/dev/null; then
        echo "Applied it to this repo's git config now — commits in THIS session already land as $_an <$_ae>."
      else
        echo "NOTE: could not write git config (lock/permissions?) — run before your first commit: git config user.name \"$_an\"; git config user.email \"$_ae\"" >&2
      fi
    fi
  fi

  # written to the repo (the sync is a property of the repo, not a scope). Existing
  # VERSION/CHANGELOG/README are never clobbered; the test runner only with --force.
  TODAY="$(date +%F)"
  REPO_NAME="$(python3 -c 'import os,sys; print(os.path.basename(os.path.abspath(sys.argv[1])))' "$DIR")"
  _ver_line="$(detect_version "$DIR")"          # "<src>\t<ver>" or empty
  if [[ -n "$_ver_line" ]]; then
    NATIVE_SRC="$(printf '%s' "$_ver_line" | cut -f1)"
    SYNC_VER="$(printf '%s' "$_ver_line" | cut -f2-)"
    echo "Detected version $SYNC_VER from $NATIVE_SRC — binding the sync check to it (not seeding VERSION)."
    # A SHADOWED VERSION file (1.14.1, #117): a greenfield run seeds VERSION, then the repo gains a
    # manifest that outranks it — the leftover file is silently ignored, so a later editor bumping it
    # sees the suite stay green while shipping the old version everywhere. Name it here; the
    # scaffolded runner fails outright when the two disagree.
    if [[ "$NATIVE_SRC" != "VERSION" && -f "$DIR/VERSION" ]]; then
      _stale_v="$(tr -d '[:space:]' < "$DIR/VERSION" 2>/dev/null || true)"
      if [[ -n "$_stale_v" && "$_stale_v" != "$SYNC_VER" ]]; then
        echo "NOTE: VERSION says $_stale_v but $NATIVE_SRC (the source of truth) says $SYNC_VER — VERSION is SHADOWED and disagrees; delete it (the scaffolded suite fails on this)." >&2
      else
        echo "NOTE: a VERSION file exists but $NATIVE_SRC wins detection — VERSION is now redundant; delete it to avoid future drift." >&2
      fi
    fi
  else
    SYNC_VER="0.1.0"                             # greenfield: seed a bare VERSION as the source of truth
    seed_if_absent "$DIR/VERSION" "version source of truth" <<EOF
$SYNC_VER
EOF
  fi

  seed_if_absent "$DIR/CHANGELOG.md" "Keep a Changelog history" <<EOF
# Changelog

All notable changes to this project are documented here. The format follows Keep a Changelog
(https://keepachangelog.com) and the project uses Semantic Versioning (https://semver.org).
Every change bumps the version and adds an entry below.

## [$SYNC_VER] - $TODAY

### Added
- Initial scaffold via repo-bootstrap (Portka standard): branch-per-change workflow, an enforced
  SemVer version sync, a basic test suite, and CI.
EOF

  seed_if_absent "$DIR/README.md" "README with a synced version line" <<EOF
# $REPO_NAME

> **Version:** $SYNC_VER

## Development

This repo follows the Portka standard workflow (see .claude/CLAUDE.md): every change goes on a
branch, updates tests + CI, and merges on green. The version follows SemVer and stays in sync with
CHANGELOG.md and the line above — enforced by:

    bash tests/run-tests.sh
EOF

  # Greenfield + an EXISTING README with no **Version:** line (#114 con 4): the three-way sync
  # (source ↔ CHANGELOG ↔ README) otherwise starts life as a two-way sync, and the line never
  # appears on its own since READMEs are never clobbered. Insert ONLY the single version line,
  # right after the first H1 — nothing else in the file is touched. Skipped when a native
  # manifest is the version source (a README line is optional there) or a Version line exists.
  if [[ -z "${NATIVE_SRC:-}" && -f "$DIR/README.md" ]] \
     && ! grep -q '\*\*Version:\*\*' "$DIR/README.md"; then
    # Dry-run resolves the SAME condition as the real run (review finding: it used to promise an
    # insertion on setext-heading READMEs the real run would then skip with a NOTE).
    if ! grep -q '^# ' "$DIR/README.md"; then
      echo "NOTE: README.md has no **Version:** line and no H1 to anchor one — add '> **Version:** $SYNC_VER' by hand so the suite's three-way sync covers it." >&2
    elif [[ -n "$NO_WRITE" ]]; then
      echo "[dry-run] README.md exists without a **Version:** line — would insert '> **Version:** $SYNC_VER' after the first H1"
    else
      python3 - "$DIR/README.md" "$SYNC_VER" <<'PY'
import sys
path, ver = sys.argv[1], sys.argv[2]
# newline='' keeps the file's own line endings: a CRLF README must not be rewritten to LF
# wholesale for a one-line insert ("nothing else touched" has to be literally true).
with open(path, newline='') as fh:
    text = fh.read()
lines = text.splitlines(keepends=True)
for i, ln in enumerate(lines):
    if ln.startswith("# "):
        eol = "\r\n" if ln.endswith("\r\n") else "\n"
        if not ln.endswith(("\n", "\r")):        # H1 is the last line, unterminated
            lines[i] = ln + eol
        lines.insert(i + 1, eol)
        lines.insert(i + 2, f"> **Version:** {ver}{eol}")
        break
with open(path, "w", newline='') as fh:
    fh.write("".join(lines))
PY
      echo "Inserted '> **Version:** $SYNC_VER' after README.md's first H1 (the third sync point; nothing else touched)."
    fi
  fi

  # A basic, dependency-light test runner that binds to the repo's version source (manifest /
  # VERSION / README) and checks SemVer + CHANGELOG/README agreement.
  RUNTESTS_PATH="$DIR/tests/run-tests.sh"
  if [[ -n "$NO_WRITE" ]]; then
    # Dry-run must mirror what the real run below would actually do — not always claim "would write"
    # for a file the real run would skip (#97 con 5: the mismatch forced a defensive git-diff pass).
    if [[ -f "$RUNTESTS_PATH" && -z "$FORCE" ]]; then
      echo "[dry-run] $RUNTESTS_PATH already exists — would leave it as-is (use --force to overwrite)"
    else
      echo "[dry-run] would write $RUNTESTS_PATH (version-sync suite)"
    fi
  elif [[ -f "$RUNTESTS_PATH" && -z "$FORCE" ]]; then
    echo "test runner already exists (use --force to overwrite): $RUNTESTS_PATH" >&2
  else
    mkdir -p "$DIR/tests"
    cat > "$RUNTESTS_PATH" <<'RUNTESTS'
#!/usr/bin/env bash
#
# run-tests.sh — basic suite scaffolded by repo-bootstrap (Portka standard).
# Binds to the repo's version source of truth (package.json / pyproject.toml / Cargo.toml /
# VERSION / README **Version:**), checks it is SemVer and that CHANGELOG.md and the README
# version line agree, then runs any tests/cases/*.sh. Exit 0 if nothing FAILed, 1 otherwise.
#
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || { echo "cannot cd to repo root: $ROOT" >&2; exit 1; }

PASS=0; FAIL=0
pass() { printf '  \033[32mPASS\033[0m  %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '  \033[31mFAIL\033[0m  %s\n' "$1"; FAIL=$((FAIL + 1)); }

# Find the version source of truth, preferring a project manifest over a bare VERSION / README.
# (Bash twin of bootstrap-repo.sh's python detect_version — same priority order by design; if you
# change one, change both. Pure bash here so the scaffold runs dependency-light in the target repo.)
detect_version() {
  local v=""
  if [[ -f package.json ]]; then
    if command -v node >/dev/null 2>&1; then
      v="$(node -e 'try{process.stdout.write(String(require("./package.json").version||""))}catch(e){}' 2>/dev/null)"
    elif command -v python3 >/dev/null 2>&1; then
      v="$(python3 -c 'import json;print(json.load(open("package.json")).get("version") or "")' 2>/dev/null)"
    else
      v="$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' package.json | head -1)"
    fi
    if [[ -n "$v" ]]; then printf 'package.json\t%s\n' "$v"; return; fi
  fi
  local f
  for f in pyproject.toml Cargo.toml; do
    if [[ -f "$f" ]]; then
      v="$(sed -n 's/^[[:space:]]*version[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$f" | head -1)"
      if [[ -n "$v" ]]; then printf '%s\t%s\n' "$f" "$v"; return; fi
    fi
  done
  if [[ -f VERSION ]]; then
    v="$(tr -d '[:space:]' < VERSION)"
    if [[ -n "$v" ]]; then printf 'VERSION\t%s\n' "$v"; return; fi
  fi
  if [[ -f README.md ]]; then
    v="$(sed -n 's/.*\*\*Version:\*\*[[:space:]]*\([0-9][^ |]*\).*/\1/p' README.md | head -1)"
    if [[ -n "$v" ]]; then printf 'README.md\t%s\n' "$v"; return; fi
  fi
}

SRC_VER="$(detect_version)"
SRC="$(printf '%s' "$SRC_VER" | cut -f1)"
VER="$(printf '%s' "$SRC_VER" | cut -f2-)"

if [[ -z "$SRC_VER" ]]; then
  fail "no version source found (package.json / pyproject.toml / Cargo.toml / VERSION / README **Version:**)"
else
  if [[ "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.]+)?$ ]]; then
    pass "version is SemVer ($VER from $SRC)"
  else
    fail "version '$VER' (from $SRC) is not SemVer"
  fi
  if [[ -f CHANGELOG.md ]]; then
    # Anchor to a real Keep-a-Changelog heading (## [x.y.z]) — a bare substring match also passed on
    # a URL, a prose mention, or an unrelated version, so a CHANGELOG with no release section for
    # $VER could slip through. Escape dots; brackets are optional (## [1.2.3] or ## 1.2.3).
    _ver_re="^##[[:space:]]+\[?${VER//./\\.}\]?([[:space:]]|\$)"
    if grep -qE "$_ver_re" CHANGELOG.md; then
      pass "CHANGELOG.md has a release section for $VER"
    else
      fail "CHANGELOG.md has no '## [$VER]' release section"
    fi
  fi
  # Cross-check the README version line only when one exists (don't force the convention on repos
  # that track their version elsewhere — requiring it is what made the old scaffold ship red, #59).
  if [[ -f README.md ]] && grep -q '\*\*Version:\*\*' README.md; then
    if grep -qF "**Version:** $VER" README.md; then
      pass "README **Version:** line matches ($VER)"
    else
      fail "README **Version:** line disagrees with $SRC ($VER)"
    fi
  fi
  # A SHADOWED VERSION file (#117): detection prefers a manifest, so a VERSION left over from a
  # greenfield bootstrap is silently ignored once package.json/pyproject.toml/Cargo.toml appears.
  # Bumping the ignored file would otherwise keep this suite green while shipping the old version.
  if [[ "$SRC" != "VERSION" && -f VERSION ]]; then
    _shadow_v="$(tr -d '[:space:]' < VERSION)"
    if [[ -n "$_shadow_v" && "$_shadow_v" != "$VER" ]]; then
      fail "VERSION says $_shadow_v but $SRC (the source of truth) says $VER — delete VERSION or sync it"
    else
      echo "  note: VERSION is redundant now that $SRC is the source of truth — delete it to avoid drift"
    fi
  fi
fi

shopt -s nullglob
# Native test suite (scaffolded by repo-bootstrap 1.12.0, #100): if this repo also carries a JS/Python
# test suite, run it HERE and fail closed on its result — so this bash runner (what CI invokes) is a
# SUPERSET of `npm test` / `pytest`, and the two can't drift green-here / red-there. Skipped with a
# note when the toolchain isn't installed, so a docs- or bash-only repo is unaffected.
# JS: let `node --test` DISCOVER its own tests (so a test outside tests/*.mjs still runs); it exits 0
# and prints "# tests 0" when it finds none, which we treat as a clean skip (no false pass/fail).
if [[ -f package.json ]] && command -v node >/dev/null 2>&1; then
  _js_out="$(node --test 2>&1)"; _js_rc=$?
  if grep -qE '(^|[^0-9])# tests 0([^0-9]|$)|no test files found' <<<"$_js_out"; then
    :   # no JS tests discovered — nothing to assert
  elif [[ "$_js_rc" -eq 0 ]]; then pass "native JS: node --test"; else fail "native JS: node --test (run 'node --test' for details)"; fi
fi
# Python: PREFER a real pytest (via the module, not just the CLI) — it runs BOTH pytest-style bare
# `def test_*()` and unittest.TestCase suites and discovers beyond tests/. Only fall back to `unittest`
# when pytest isn't importable, and then trust it ONLY if it actually ran a test: `unittest discover`
# silently IGNORES bare-function tests and still prints "OK" on 0 collected, which would false-green a
# pytest-style suite (review finding). When present tests can't be run, emit a NOTE, never a PASS.
_py_tests=(tests/test_*.py tests/*_test.py test_*.py)
if [[ ${#_py_tests[@]} -gt 0 || -f pyproject.toml ]]; then
  if python3 -c 'import pytest' >/dev/null 2>&1; then
    python3 -m pytest -q >/dev/null 2>&1; _py_rc=$?
    if [[ "$_py_rc" -eq 0 ]]; then pass "native Py: pytest"
    elif [[ "$_py_rc" -eq 5 ]]; then :          # pytest exit 5 = no tests collected — clean skip
    else fail "native Py: pytest (run 'python3 -m pytest' for details)"; fi
  elif [[ ${#_py_tests[@]} -gt 0 ]] && command -v python3 >/dev/null 2>&1; then
    _ut_out="$(python3 -m unittest discover -s tests -p 'test_*.py' 2>&1)"; _ut_rc=$?
    if grep -qE '^Ran [1-9][0-9]* test' <<<"$_ut_out"; then
      if [[ "$_ut_rc" -eq 0 ]]; then pass "native Py: unittest"; else fail "native Py: unittest (run 'python3 -m unittest discover -s tests' for details)"; fi
    else
      echo "  note: Python tests present but no pytest installed and unittest collected 0 (pytest-style?) — install pytest to run them here"
    fi
  fi
fi

for t in tests/cases/*.sh; do
  if bash "$t"; then pass "case: $t"; else fail "case: $t"; fi
done

echo
echo "Summary: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
RUNTESTS
    chmod +x "$RUNTESTS_PATH"
    echo "Wrote $RUNTESTS_PATH"
  fi

  # Native version-sync test (1.2.0): when the repo has a JS/Python manifest, also emit the sync
  # check in its OWN runner (node:test / unittest) so `npm test` / `pytest` enforces it — not just
  # the standalone bash runner the #59 reporter wanted to avoid. (Cargo/others: see IMPROVEMENTS.)
  case "${NATIVE_SRC:-}" in
    package.json)
      NT="$DIR/tests/version-sync.test.mjs"
      if [[ -n "$NO_WRITE" ]]; then
        if [[ -e "$NT" ]]; then
          echo "[dry-run] $NT already exists — would leave it as-is"
        else
          echo "[dry-run] would write $NT (node:test version sync)"
        fi
      elif [[ -e "$NT" ]]; then
        echo "exists, leaving as-is: $NT" >&2
      else
        mkdir -p "$DIR/tests"
        cat > "$NT" <<'MJS'
// version-sync.test.mjs — assert package.json's version is valid SemVer and documented in
// CHANGELOG.md. Scaffolded by repo-bootstrap (Portka standard); run with `node --test` (or vitest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const version = JSON.parse(readFileSync(new URL("../package.json", import.meta.url))).version;

test("version is valid SemVer", () => {
  assert.match(version, /^\d+\.\d+\.\d+([-+][0-9A-Za-z.]+)?$/);
});

test("CHANGELOG.md has a release section for the current version", () => {
  const log = readFileSync(new URL("../CHANGELOG.md", import.meta.url), "utf8");
  // Anchor to a Keep-a-Changelog heading (## [x.y.z]), not a bare substring: a loose match also
  // passed on a URL, a prose mention, or an unrelated version. Brackets optional; dots escaped.
  const esc = version.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const heading = new RegExp(String.raw`^##\s+\[?${esc}\]?(\s|$)`, "m");
  assert.ok(heading.test(log), `CHANGELOG.md has no "## [${version}]" release section`);
});
MJS
        echo "Wrote $NT (node:test — run with 'node --test')"
      fi
      # Wire up `npm test` so the sync test actually runs via the repo's own command. `node --test`
      # (bare) auto-discovers tests/*.test.mjs; `node --test tests/` is a trap (ERR_MODULE_NOT_FOUND).
      # Only add a `test` script if there's none — never clobber an existing one (ambient P1).
      PKG="$DIR/package.json"
      if [[ -n "$NO_WRITE" ]]; then
        echo "[dry-run] would set package.json scripts.test = 'node --test' (if absent)"
      elif [[ -f "$PKG" ]]; then
        _test_wire="$(python3 - "$PKG" <<'PY'
import json, sys
p = sys.argv[1]
try:
    d = json.load(open(p, encoding="utf-8"))
except Exception:
    print("skip"); sys.exit(0)
scripts = d.get("scripts")
if not isinstance(scripts, dict):
    scripts = {}
cur = scripts.get("test")
if (not cur) or ("no test specified" in str(cur)):   # unset or npm's default placeholder
    scripts["test"] = "node --test"
    d["scripts"] = scripts
    json.dump(d, open(p, "w", encoding="utf-8"), indent=2)
    open(p, "a", encoding="utf-8").write("\n")
    print("wrote")
else:
    print("keep")
PY
)"
        case "$_test_wire" in
          wrote) echo "Set package.json scripts.test = 'node --test' (wires up 'npm test')" ;;
          keep)
            # Don't cry wolf (#126): a bare `node --test` — which is exactly what THIS script writes
            # when the field is absent — discovers tests/*.test.mjs via its default patterns, as do
            # vitest/jest with default config. Warning there taught people to ignore the warnings.
            _ts="$(python3 -c '
import json,sys
try: print((json.load(open(sys.argv[1])).get("scripts") or {}).get("test") or "")
except Exception: pass
' "$DIR/package.json" 2>/dev/null || true)"
            if [[ "$_ts" =~ (^|[^-])node[[:space:]]+--test([[:space:]]|$) ]] \
               || [[ "$_ts" == *vitest* ]] || [[ "$_ts" == *jest* ]]; then
              echo "package.json already has a test script ('$_ts') — leaving it as-is; it discovers tests/version-sync.test.mjs by default, so 'npm test' covers the version sync."
            else
              echo "package.json already has a test script ('$_ts') — leaving it as-is. Check that it covers tests/version-sync.test.mjs (a bare 'node --test' does; note 'node --test tests/' does NOT — it tries to execute the directory). Otherwise the bash runner still enforces the sync (#97 con 6, #126)." >&2
            fi
            ;;
        esac
      fi
      ;;
    pyproject.toml)
      NT="$DIR/tests/test_version_sync.py"
      if [[ -n "$NO_WRITE" ]]; then
        if [[ -e "$NT" ]]; then
          echo "[dry-run] $NT already exists — would leave it as-is"
        else
          echo "[dry-run] would write $NT (unittest version sync)"
        fi
      elif [[ -e "$NT" ]]; then
        echo "exists, leaving as-is: $NT" >&2
      else
        mkdir -p "$DIR/tests"
        cat > "$NT" <<'PYT'
# test_version_sync.py — assert pyproject.toml's version is valid SemVer and documented in
# CHANGELOG.md. Scaffolded by repo-bootstrap (Portka standard); run with `pytest` or `python -m unittest`.
import re
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent


def project_version():
    txt = (ROOT / "pyproject.toml").read_text(encoding="utf-8")
    m = re.search(r'(?m)^\s*version\s*=\s*"([^"]+)"', txt)
    return m.group(1) if m else ""


class VersionSync(unittest.TestCase):
    def test_semver(self):
        self.assertRegex(project_version(), r"^\d+\.\d+\.\d+([-+][0-9A-Za-z.]+)?$")

    def test_changelog_has_version(self):
        v = project_version()
        self.assertTrue(v, "no version in pyproject.toml")
        # Anchor to a Keep-a-Changelog heading (## [x.y.z]), not a bare substring: a loose match
        # also passed on a URL, a prose mention, or an unrelated version. Brackets optional.
        log = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
        heading = re.compile(r"(?m)^##\s+\[?%s\]?(\s|$)" % re.escape(v))
        self.assertRegex(log, heading, 'no "## [%s]" release section in CHANGELOG.md' % v)


if __name__ == "__main__":
    unittest.main()
PYT
        echo "Wrote $NT (unittest — run with 'pytest' or 'python -m unittest')"
      fi
      ;;
  esac

  # CI for the standard: a specifically-named workflow that runs the suite. Skip when the repo
  # already has CI so we don't collide with / duplicate it, unless --force (#59 minor).
  WF_STD="$DIR/.github/workflows/portka-standard.yml"
  shopt -s nullglob
  _existing_wf=("$DIR"/.github/workflows/*.yml "$DIR"/.github/workflows/*.yaml)
  shopt -u nullglob
  if [[ -n "$NO_WRITE" ]]; then
    # _existing_wf is already computed above, so dry-run can name the real outcome (#97 con 5). One
    # subtlety (review finding): with BOTH --ci and --portka-standard, the --ci block above would have
    # written validate.yml BEFORE this detection runs — so in a real run it counts as "existing CI" and
    # portka-standard.yml is skipped. _existing_wf was globbed before that hypothetical write, so add it
    # back here for the dry-run count, else dry-run over-promises "would write portka-standard.yml".
    _eff_wf=${#_existing_wf[@]}
    _dry_own_ci=""
    if [[ -n "$ADD_CI" && ! -f "$DIR/.github/workflows/validate.yml" ]]; then _eff_wf=$((_eff_wf + 1)); _dry_own_ci=1; fi
    if [[ "$_eff_wf" -gt 0 && -z "$FORCE" ]]; then
      if [[ -n "$_dry_own_ci" && "$_eff_wf" -eq 1 ]]; then
        echo "[dry-run] would use the validate.yml written by --ci above (it already runs tests/run-tests.sh) — would NOT add portka-standard.yml"
      else
        echo "[dry-run] existing CI detected (${_eff_wf} workflow(s)) — would NOT add portka-standard.yml (use --force to add it anyway)"
      fi
    elif [[ -f "$WF_STD" && -z "$FORCE" ]]; then
      echo "[dry-run] $WF_STD already exists — would leave it as-is (use --force to overwrite)"
    else
      echo "[dry-run] would write $WF_STD (runs tests/run-tests.sh)"
    fi
  elif [[ ${#_existing_wf[@]} -gt 0 && -z "$FORCE" ]]; then
    # When the ONLY "existing CI" is the validate.yml this very run just wrote, say that — the old
    # message read as "unknown pre-existing CI found; go verify it runs the suite" (#114 con 2).
    if [[ -n "$_CI_WROTE_VALIDATE" && ${#_existing_wf[@]} -eq 1 \
          && "${_existing_wf[0]}" == "$DIR/.github/workflows/validate.yml" ]]; then
      echo "using the validate.yml written above — it already runs tests/run-tests.sh; not adding portka-standard.yml."
    else
      echo "existing CI detected (${#_existing_wf[@]} workflow(s)); not adding portka-standard.yml — make sure your CI runs 'bash tests/run-tests.sh' (use --force to add it anyway)." >&2
    fi
  elif [[ -f "$WF_STD" && -z "$FORCE" ]]; then
    echo "CI workflow already exists (use --force to overwrite): $WF_STD" >&2
  else
    mkdir -p "$DIR/.github/workflows"
    cat > "$WF_STD" <<'YAML'
name: portka-standard

on:
  # push is restricted to main so a commit on a branch WITH an open PR doesn't run this workflow
  # twice (once for push, once for pull_request) — same coverage, half the Actions minutes (#126).
  push:
    branches: [main]
  pull_request:
  # Re-run a run lost to a GitHub incident (or one whose checks never registered) by hand.
  workflow_dispatch:

# Least privilege (#128): the suite only reads the checkout. Without this block the job token gets
# the repo's default (often write) scope while repo-controlled scripts run.
permissions:
  contents: read

jobs:
  checks:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7   # v5+ run on Node 24; v4 is a Node 20 action (#128)
        with:
          persist-credentials: false  # don't leave the token in .git/config for repo scripts
__SETUP_NODE__      # Fail CLOSED (#128): the standard merges on green, so a PR that renames or deletes the runner
      # must go red — the old skip-when-missing fallback turned that PR green, and green merges.
      - name: Run tests
        run: bash tests/run-tests.sh
YAML
    # Fill in (or strip) the Node setup step now that the file exists (#126).
    # shellcheck disable=SC2016  # single quotes are deliberate: this is Python source, not shell.
    SN="$(_setup_node_step)" python3 -c '
import os, sys
p = sys.argv[1]
# READ first, THEN write: open(p,"w") truncates immediately, so doing it inline would blank the
# file before the read ever ran (caught in testing — it produced an empty workflow).
src = open(p).read()
sn = os.environ.get("SN", "")
# $(...) strips the trailing newline, which would weld the next step onto node-version.
if sn and not sn.endswith("\n"):
    sn += "\n"
open(p, "w").write(src.replace("__SETUP_NODE__", sn))
' "$WF_STD"
    echo "Wrote $WF_STD"
  fi
fi

# One compact line, not a warning banner (#114 con 5: the old multi-line classifier warning printed
# even on clean successful runs — noise). The fallback matters only if a permission prompt blocked
# the settings write, which this script can't observe; state it as a conditional, once.
{
  echo ""
  echo "(If a permission prompt blocked the .claude/settings.json write, the no-write fallback is:"
  echo "  /plugin marketplace add ${MARKET_REPO}"
  if [[ ${#PLUGINS[@]} -gt 0 ]]; then
    for _p in "${PLUGINS[@]}"; do
      [[ -n "$_p" ]] && echo "  /plugin install ${_p}@${MARKET_NAME}"
    done
  else
    echo "  /plugin install <name>@${MARKET_NAME}"
  fi
  echo " — a human-run /plugin command isn't permission-gated.)"
} >&2

if [[ -n "$DRY_RUN" ]]; then
  echo "Done (dry-run — nothing was written). Re-run without --dry-run to apply."
else
  echo "Done. Commit .claude/settings.json (and any workflow) so everyone who works in the repo gets it."
  echo "Web sessions (claude.ai/code) can't add a marketplace from a repo's settings. For those, add it to"
  echo "your account once: claude.ai > Plugins > Add > Add marketplace > ${MARKET_REPO}"
fi
