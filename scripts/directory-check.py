#!/usr/bin/env python3
"""directory-check.py - would Anthropic's plugin directory accept each plugin folder?

The directory (https://claude.ai/directory/manage) judges one plugin FOLDER at a time, because that folder
is all anyone who installs it gets. `claude plugin validate` only checks that the files are well formed. The
README, license, icon and file rules are the portal's own, so this repeats the ones that can be checked from
here, where CI sees them: https://claude.com/docs/plugins/pre-submission-checklist.md (read 2026-12-25)

  scripts/directory-check.py                 # every folder in plugins/
  scripts/directory-check.py plugins/<name>  # just that one

Exit 0 = ready to submit; 1 = something would be blocked, or should be fixed first (named); 2 = usage error.
The portal also runs a security scan, and a person reads each new listing. This can't stand in for either.
"""
import glob
import json
import os
import re
import struct
import subprocess
import sys

IMAGES = (".png", ".jpg", ".jpeg", ".gif", ".webp")
FONTS = (".woff", ".woff2", ".ttf", ".otf")
JUNK = {".ds_store", "thumbs.db", "desktop.ini", "__macosx"}


def files_in(folder):
    """What the directory would see: committed files, or everything on disk outside a git repo."""
    got = subprocess.run(["git", "-C", folder, "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    names = [n for n in got.stdout.decode().split("\0") if n] if got.returncode == 0 else []
    if not names:
        names = [os.path.relpath(os.path.join(at, f), folder) for at, _, fs in os.walk(folder) for f in fs]
    return [n for n in names if os.path.lexists(os.path.join(folder, n))]


def check(folder):
    """(what blocks a submission, what to fix first anyway, what sends it to a reviewer, the manifest)"""
    blocks, fixes, holds = [], [], []
    with open(os.path.join(folder, ".claude-plugin", "plugin.json"), encoding="utf-8") as f:
        manifest = json.load(f)
    if not re.fullmatch(r"[a-z0-9]([a-z0-9-]{0,62}[a-z0-9])?", manifest.get("name", "")):
        blocks.append("name must be lowercase letters, digits and hyphens, up to 64")
    for key in ("description", "author", "version"):
        if not manifest.get(key):
            fixes.append(f"plugin.json has no {key}")

    readme = os.path.join(folder, "README.md")
    text = open(readme, encoding="utf-8").read() if os.path.isfile(readme) else ""
    words = len(re.sub(r"```.*?```", " ", text, flags=re.S).split())
    if not text:
        blocks.append("no README.md in the plugin folder (the one at the repo root doesn't count)")
    elif words < 40:
        blocks.append(f"README.md has {words} words outside code blocks; it needs 40")
    if not manifest.get("license") and not any(n.upper().startswith("LICENSE") for n in os.listdir(folder)):
        blocks.append("no license in plugin.json and no LICENSE file")

    # The portal takes a plugin with no icon, but it reads the file only once, when the plugin is first saved
    # or submitted. So it has to be right by then.
    icon = os.path.join(folder, ".claude-plugin", "icon.png")
    head = open(icon, "rb").read(24) if os.path.isfile(icon) else b""
    if head[:8] != b"\x89PNG\r\n\x1a\n":
        fixes.append("no PNG at .claude-plugin/icon.png (it's only read on the first submission)")
    else:
        wide, high = struct.unpack(">II", head[16:24])
        if wide != high or not 512 <= wide <= 2048 or os.path.getsize(icon) >= 2_000_000:
            fixes.append(f"icon.png is {wide}x{high}; it must be square, 512 to 2048 px, under 2 MB")

    names = files_in(folder)
    if len(names) > 512:
        holds.append(f"{len(names)} files (over 512)")
    for name in names:
        path = os.path.join(folder, name)
        if os.path.islink(path):
            blocks.append(f"{name} is a symbolic link")
            continue
        if any(part.lower() in JUNK for part in name.split("/")):
            blocks.append(f"{name} is a system file")
        if name.lower().endswith(IMAGES + FONTS):
            continue
        with open(path, "rb") as f:
            data = f.read()
        if len(data) > 256 * 1024:
            holds.append(f"{name} is {len(data) // 1024} KB (over 256)")
        if b"\0" in data:
            holds.append(f"{name} isn't text, an image or a font")

    # From a subfolder of a repo, a hook may name paths from ${CLAUDE_PLUGIN_ROOT} and nothing fancier. A
    # script it runs that uses variables of its own isn't followed by the scanner: a person reads it instead.
    hooks = os.path.join(folder, "hooks", "hooks.json")
    if os.path.isfile(hooks):
        with open(hooks, encoding="utf-8") as f:
            events = json.load(f).get("hooks", {})
        for command in [h.get("command", "") for groups in events.values() for g in groups for h in g["hooks"]]:
            plain = command.replace("${CLAUDE_PLUGIN_ROOT}", "")
            if re.search(r"[$`*?]| -c ", plain):
                blocks.append(f"hook command does more than run a file in the plugin: {command}")
            for script in re.findall(r"\$\{CLAUDE_PLUGIN_ROOT\}/([^\s\"']+)", command):
                path = os.path.join(folder, script)
                if not os.path.isfile(path):
                    blocks.append(f"hook runs {script}, which isn't there")
                elif re.search(r"\$(?!\{CLAUDE_PLUGIN_ROOT\})|`", open(path, encoding="utf-8").read()):
                    holds.append(f"{script} runs at session start and uses shell variables")
    return blocks, fixes, holds, manifest


def main(args):
    if any(a.startswith("-") for a in args):
        print(__doc__.strip())
        return 0 if args in (["-h"], ["--help"]) else 2
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    folders = args or sorted(os.path.dirname(os.path.dirname(p))
                             for p in glob.glob(os.path.join(root, "plugins", "*", ".claude-plugin", "plugin.json")))
    failed = False
    for folder in folders:
        try:
            blocks, fixes, holds, manifest = check(folder)
        except (OSError, ValueError) as e:
            print(f"{folder}: can't read it as a plugin ({e})", file=sys.stderr)
            return 2
        failed = failed or bool(blocks or fixes)
        verdict = "BLOCKED" if blocks else "fix first" if fixes else "ready to submit"
        print(f"{manifest.get('name')} {manifest.get('version')}: {verdict}")
        for line in blocks:
            print(f"  blocks: {line}")
        for line in fixes:
            print(f"  fix first: {line}")
        for line in holds:
            print(f"  a reviewer will read it (the portal says \"Policy hold\"): {line}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
