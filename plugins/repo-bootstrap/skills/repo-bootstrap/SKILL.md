---
name: repo-bootstrap
description: Set up a repository to use Claude Code plugins from the portka-tools marketplace. Use when the user wants to onboard a repo to a marketplace/plugin, enable a plugin in a specific repo, scaffold .claude/settings.json (+ optional CI), get their plugins working in web sessions, or asks for the Portka standard / to standardize how Claude works in a repo.
---

# Repo Bootstrap

Give everyone who works in a repo the same plugins. The mechanism is a committed
**`.claude/settings.json`** that declares the marketplace and enables the plugins. This skill
writes it (and optional CI). On a new computer, each person also runs
`claude plugin install <name>@portka-tools --scope project` once.

**It isn't enough for web sessions (claude.ai/code), so say so.** Adding a marketplace takes a trust
prompt that hosted sessions never show, so they skip the one a repo names
([what carries over](https://code.claude.com/docs/en/cloud-environments#what-carries-over-from-your-setup),
checked 2026-12-25). The user adds it to their account once, and it then loads in every session
they're signed in to, web included: **claude.ai → Plugins → Add → Add marketplace →
`cportka/claude-plugins`**, then add the plugins they want and turn on **Sync automatically**.

One person on one computer doesn't need a file in the repo at all:
`/plugin install <name> --marketplace cportka/claude-plugins` covers all their local repos.

## Steps

1. **Ask** which plugins to enable (e.g. `video-bug-analyzer`), whether to add CI, and whether to
   apply the **Portka standard setup** (`--portka-standard`, below).
   Default marketplace: `portka-tools` (`cportka/claude-plugins`).
   **Unattended/autonomous session (nobody to ask)?** Use the deterministic default:
   `--portka-standard --scope project --ci` (repo-bootstrap enables itself automatically), plus
   `--identity "Name <email>"` when the owner's identity is known (#114 con 5).
2. **Run** the script:
   ```
   ${CLAUDE_PLUGIN_ROOT}/skills/repo-bootstrap/scripts/bootstrap-repo.sh \
     --plugin <name> [--plugin <name> ...] [--ci] [--dir <repo-root>] [--dry-run] [--auto-update] \
     [--portka-standard] [--scope user|project|both] [--print-only]
   ```
   `--dry-run` previews without writing (and states the real outcome per file). `--auto-update`
   is catalog-only on third-party marketplaces — `claude plugin update <name>@<marketplace>` is
   the reliable refresh (see `--help`). Merges never clobber other keys; invalid existing JSON
   stops the run rather than risk data loss.
3. **Review + commit** `.claude/settings.json` (and any workflow). It's read at session start, so it
   takes effect in the next session.
4. **Web sessions too?** Give the user the claude.ai step above. It's theirs to do: a session can't
   add a marketplace to their account.

Resulting file:

```json
{
  "extraKnownMarketplaces": {
    "portka-tools": { "source": { "source": "github", "repo": "cportka/claude-plugins" } }
  },
  "enabledPlugins": { "video-bug-analyzer@portka-tools": true }
}
```

## Portka standard setup (`--portka-standard`)

Installs **the contract**: describe a feature or next step and it's understood Claude branches
fresh from `main`, builds + tests fully, opens the PR, merges on CI green, and hands the PR back
for the user to delete as confirmation. Concretely (all idempotent, never clobbering; full
inventory in `--help`): the managed **workflow `CLAUDE.md`** block (version-stamped; the
SessionStart hook flags a stale copy), the committed **`.claude/commit-identity`** declaration
(applied to git config immediately by this run *and* each session after — the end of identity
setup, including in the bootstrapping session itself), a **permissions allowlist** for the loop
it pre-authorizes (git/`gh`, the test runner, the GitHub MCP PR/CI tools, web lookups) plus a
**deny list** for what it forbids (force-push, push to `main`, tags/releases, admin merge,
disabling workflows), an enforced **SemVer sync** with `tests/run-tests.sh` + CI (native
`node --test`/`pytest` version-sync tests for JS/Python repos), and the **corrected
`stop-hook-git-check.sh`** that stops hosted sessions false-flagging GitHub's squash-merge
commits — **reported** at session start and installed only on request with `--heal-stop-hook`
(it lives outside the plugin directory, so nothing writes it unasked; a `.stock.bak` backup is
kept). Run that flag when a session starts flagging merged commits as unpushed/unverified —
**ask the user once, early**, rather than living with the false flag all session.

**Say this up front:** a hosted session reads a repo's `CLAUDE.md`, and its hooks and deny rules when
that repo is the only one attached. It ignores the **allow** rules, which need the same trust prompt
as a marketplace, so use Auto mode there. On your own computer the allow rules apply once you trust
the folder. The scaffolded CI **fails closed** (no runner = red), runs with a
read-only token, and the SessionStart hook flags an older scaffold still in a repo.

The decisions the agent must make: **which plugins**, **`--scope`** (`user` = `~/.claude`,
`project` = committed `./.claude` for the team, `both` = default), and **committing the project
files** so everyone gets them. Existing files are never overwritten
(test runner only with `--force`); `--home` redirects user-scope writes (mainly for tests).

## When the `.claude/settings.json` write is blocked (`--print-only`)

In a **web session under auto mode**, Claude Code's permission classifier can **refuse** an
agent-written `.claude/settings.json` (it flags adding a marketplace + enabling plugins + a
permissions allowlist as untrusted self-modification). That's the very file this skill exists to
write. When that happens:

1. **Ask the user to approve** the write explicitly, rather than silently eating the denial.
2. If still blocked, run with **`--print-only`**: it prints the exact `.claude/settings.json` (and,
   with `--portka-standard`, the `CLAUDE.md` workflow block) to stdout. Have the **user create/paste
   the file by hand** — a human-authored write isn't classifier-gated — then commit it. The
   version/sync scaffold isn't classifier-gated, so re-run without `--print-only` to write it.
