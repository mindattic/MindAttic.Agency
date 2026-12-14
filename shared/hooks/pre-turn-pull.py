#!/usr/bin/env python3
"""
Pre-turn pull (MAT-T572): a UserPromptSubmit hook that fast-forwards a stale checkout before the turn starts.

It reads the stale marker the repo-pushed contract defines (MindAttic.Orchestrator docs/contracts/REPO_PUSHED.md,
M.ORCH-T3315): `.git/mindattic/origin-head` (inside the folder a `.git` file's `gitdir:` names, when `.git` is a
file), one line `<branch> <sha> <eventId>`. The orchestrator daemon writes it when it hears a push; this hook only
reads it, never writes it.

- No marker, a malformed one, a checkout not on `<branch>`, or a HEAD that already contains `<sha>`: silent, and no
  network call (the marker check reads files only; git runs only once a marker names a sha HEAD lacks).
- Clean and behind: `git fetch origin <branch>` then `git merge --ff-only origin/<branch>` (what `git pull --ff-only`
  does), each time-bounded, then a one-line context note naming the commits it took.
- Dirty (tracked changes) or diverged (local commits origin lacks): no pull; a context note saying how far behind it
  is and what to do. It never stashes, resets, rebases or discards anything.

Any failure (no git, timeout, offline) is a note at most; the hook always exits 0 so it never blocks a turn.
MINDATTIC_PRETURN_PULL_SECS bounds each git network step (default 20 seconds).
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

SHA = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")
DEFAULT_SECS = 20


def budget():
    try:
        v = float(os.environ.get("MINDATTIC_PRETURN_PULL_SECS") or DEFAULT_SECS)
        return v if v > 0 else DEFAULT_SECS
    except ValueError:
        return DEFAULT_SECS


def find_checkout(start):
    """(work tree, git dir) of the checkout holding start, by reading files only; (None, None) when there is none."""
    try:
        d = Path(start).resolve()
    except Exception:
        return None, None
    for top in [d, *d.parents]:
        dot = top / ".git"
        if dot.is_dir():
            return top, dot
        if dot.is_file():
            try:
                line = dot.read_text(encoding="utf-8-sig").strip()
            except Exception:
                return None, None
            if not line.startswith("gitdir:"):
                return None, None
            g = Path(line[len("gitdir:"):].strip())
            return top, (g if g.is_absolute() else (top / g)).resolve()
    return None, None


def read_marker(git_dir):
    """(branch, sha, eventId) from the stale marker, or None when it is missing or malformed ("nothing known")."""
    try:
        parts = (git_dir / "mindattic" / "origin-head").read_text(encoding="utf-8-sig").split()
    except Exception:
        return None
    if len(parts) != 3:
        return None
    branch, sha, event = parts[0], parts[1].lower(), parts[2]
    if not SHA.match(sha) or branch.startswith("refs/") or not branch:
        return None
    return branch, sha, event


def current_branch(git_dir):
    try:
        head = (git_dir / "HEAD").read_text(encoding="utf-8-sig").strip()
    except Exception:
        return None
    return head[len("ref: refs/heads/"):] if head.startswith("ref: refs/heads/") else None


def git(top, *args, timeout=10):
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GCM_INTERACTIVE="never")
    r = subprocess.run(["git", "-C", str(top), *args], capture_output=True, text=True, encoding="utf-8",
                       errors="replace", timeout=timeout, env=env, stdin=subprocess.DEVNULL)
    # rstrip, not strip: porcelain lines start with a status column that may be a space, and stripping the whole output
    # would shift the first line's path by one character (MAT-T609).
    return r.returncode, (r.stdout or "").rstrip(), (r.stderr or "").strip()


def contains(top, sha):
    """True when HEAD already has sha (the object exists and is an ancestor of HEAD)."""
    if git(top, "cat-file", "-e", sha + "^{commit}")[0] != 0:
        return False
    return git(top, "merge-base", "--is-ancestor", sha, "HEAD")[0] == 0


def commits(n):
    return f"{n} commit{'' if n == 1 else 's'}"


def check(cwd):
    """The context note for this turn, or None to stay silent."""
    top, git_dir = find_checkout(cwd)
    if top is None:
        return None
    marker = read_marker(git_dir)
    if marker is None:
        return None
    branch, sha, _event = marker
    if current_branch(git_dir) != branch:
        return None
    if contains(top, sha):
        return None

    secs = budget()
    remote = f"origin/{branch}"
    short = sha[:8]
    try:
        code, _, err = git(top, "fetch", "--quiet", "--no-tags", "origin", branch, timeout=secs)
    except subprocess.TimeoutExpired:
        return (f"[pre-turn pull] {top.name} is behind {remote} (a push to {short} was announced) but the fetch "
                f"timed out after {secs:g}s, so nothing was pulled. Run `git pull --ff-only` before relying on "
                f"{branch} being current.")
    if code != 0:
        return (f"[pre-turn pull] {top.name} is behind {remote} (a push to {short} was announced) but "
                f"`git fetch origin {branch}` failed ({err.splitlines()[-1] if err else 'no detail'}), so nothing "
                f"was pulled. Run `git pull --ff-only` once origin is reachable.")

    code, out, _ = git(top, "rev-list", "--left-right", "--count", f"HEAD...{remote}")
    if code != 0:
        return None
    try:
        ahead, behind = (int(x) for x in out.split())
    except ValueError:
        return None
    if behind == 0:
        return None  # origin no longer has anything HEAD lacks (the marker is older than what is here)

    if ahead > 0:
        return (f"[pre-turn pull] {top.name} has diverged from {remote}: {commits(behind)} behind and "
                f"{commits(ahead)} ahead, so nothing was pulled. Merge it in with `git merge --no-edit {remote}` "
                f"(the fetch is done), resolve any conflicts in your own files, then carry on; never rebase, "
                f"stash or reset a shared checkout.")

    code, dirty_out, _ = git(top, "status", "--porcelain", "--untracked-files=no")
    dirty = [ln[3:].split(" -> ")[-1].strip('"') for ln in dirty_out.splitlines() if ln.strip()] if code == 0 else []
    if dirty:
        code, incoming_out, _ = git(top, "diff", "--name-only", "HEAD", remote)
        incoming = set(incoming_out.splitlines()) if code == 0 else set()
        clash = sorted(p for p in dirty if p in incoming)
        if clash:
            shown = ", ".join(clash[:5]) + (f" and {len(clash) - 5} more" if len(clash) > 5 else "")
            how = (f"the incoming commits also change {len(clash)} of the dirty files ({shown}): land or commit "
                   f"that work first, then `git merge --ff-only {remote}`")
        else:
            how = (f"none of the incoming commits touch the dirty files, so `git merge --ff-only {remote}` "
                   f"(the fetch is done) will take them and leave that work alone")
        return (f"[pre-turn pull] {top.name} is {commits(behind)} behind {remote}, and {len(dirty)} tracked "
                f"file{'' if len(dirty) == 1 else 's'} have uncommitted changes, so nothing was pulled. {how[0].upper()}"
                f"{how[1:]}. Never stash, reset or discard someone else's changes to make it fit.")

    try:
        code, _, err = git(top, "merge", "--ff-only", "--quiet", remote, timeout=secs)
    except subprocess.TimeoutExpired:
        return (f"[pre-turn pull] {top.name} is {commits(behind)} behind {remote}; the fast-forward timed out "
                f"after {secs:g}s. Check `git status`, then `git merge --ff-only {remote}`.")
    if code != 0:
        return (f"[pre-turn pull] {top.name} is {commits(behind)} behind {remote}; `git merge --ff-only` refused "
                f"({err.splitlines()[-1] if err else 'no detail'}), so nothing changed. Check `git status`, then "
                f"`git merge --ff-only {remote}`.")
    return (f"[pre-turn pull] Fast-forwarded {top.name} by {commits(behind)} to {remote} before this turn "
            f"(a push to {short} was announced). Files you read earlier in this session may have changed; re-read "
            f"before editing them.")


def main():
    try:
        sys.stdout.reconfigure(encoding="utf-8")
    except Exception:
        pass
    try:
        raw = sys.stdin.read()
        data = json.loads(raw) if raw.strip() else {}
    except Exception:
        data = {}
    cwd = (data.get("cwd") if isinstance(data, dict) else None) or os.getcwd()
    try:
        note = check(cwd)
    except Exception:
        note = None
    if note:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": note}}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
