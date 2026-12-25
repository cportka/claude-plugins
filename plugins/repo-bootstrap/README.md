# repo-bootstrap

Give everyone who works in a repository the same Claude Code plugins.

It writes the project's `.claude/settings.json`, or merges into the one you have, and can add a GitHub
Actions workflow that runs your tests.

It can also install the Portka standard, a written working agreement for Claude. You describe a
change. Claude makes a branch, builds and tests the change, opens a pull request, merges it once every
check passes, and gives you the link. Releases stay with you.

## Install

In Claude Code:

```
/plugin install repo-bootstrap --marketplace cportka/claude-plugins
```

On a version before 2.1.275, run `/plugin marketplace add cportka/claude-plugins` first, then
`/plugin install repo-bootstrap@portka-tools`.

## Try it

- "Set this repo up to use video-bug-analyzer."
- "Set this repo up with the Portka standard, but show me what you'd write first."

## Web sessions need one more step

Sessions on claude.ai/code don't add a marketplace that a repo's settings name, because they never show
the trust prompt it takes. Add it to your account instead, once: on claude.ai, open **Plugins → Add →
Add marketplace**, enter `cportka/claude-plugins`, then add the plugins you want. They load wherever
you're signed in, web sessions included.

The working agreement below does reach web sessions, because it's a file in the repo.

## What it writes when you run it

Add `--dry-run` to see everything first and write nothing.

- **Always:** `.claude/settings.json`, with the marketplace and the plugins you chose. Each person then
  runs `claude plugin install <name>@portka-tools --scope project` once on their own computer.
- **With `--ci`:** a workflow that runs `tests/run-tests.sh`.
- **With `--portka-standard`:**
  - `.claude/CLAUDE.md`, holding the working agreement between two marker lines, so your own notes stay
    as they are.
  - **Permission rules in `settings.json`.** Claude may then run git commands, GitHub pull request,
    issue and workflow commands, your test script and web lookups without asking each time (web
    sessions ignore this part). Other rules block force pushes, pushes to `main`, pushing tags,
    creating releases, admin merges and turning workflows off.
  - `.claude/commit-identity`, the name and email that commits should use, and the same in this
    repository's git settings if they're unset or a no-reply default.
  - A version number and a check that it stays in step, a README, a changelog, a basic test script and a
    workflow, wherever the repo has none.
  - The same agreement and permission rules in your own `~/.claude`, so they apply to all your
    projects. Use `--scope project` to keep them to this repo.

## What runs when a session starts

One short script. It uses no network and installs nothing.

- If the repo has a `.claude/commit-identity` file and git has no name set, or only a no-reply default,
  it sets git's name and email for that repo only. `PORTKA_NO_IDENTITY=1` turns this off.
- It tells Claude if the repo's copy of the agreement or its workflow is out of date.
- It tells Claude if a known fault is present in the stock end-of-turn git check, and how to fix it. It
  replaces that file only if you ask (`--heal-stop-hook`) or set `PORTKA_HEAL_STOP_HOOK=1`, and it
  keeps a backup.

## What you need

`bash`, `git` and `python3`.

## More

[Source and changelog](https://github.com/cportka/claude-plugins) ·
[Privacy](https://github.com/cportka/claude-plugins/blob/main/PRIVACY.md) ·
[Security](https://github.com/cportka/claude-plugins/blob/main/SECURITY.md) ·
[MIT license](https://github.com/cportka/claude-plugins/blob/main/LICENSE), © Chris Portka
