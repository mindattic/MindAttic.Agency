#!/usr/bin/env python3
# MindAttic commit gate (M.ORCH-T1530): agents sharing one checkout on main must not commit, unstage or close each
# other's unfinished work. Unity.GridGame 2026-11-08: two commits swept in another ticket's uncommitted JSON, one
# committed another agent's in-progress tool plus 33 half-processed portraits and closed that agent's ticket.
#
# Two halves, one script:
#
#   CLI hook (PreToolUse / PostToolUse / SubagentStart / SubagentStop / SessionEnd; wired by install-hooks.ps1)
#     - tracks, per repo, which agent (session + subagent id) modified which path, and for which ticket: Edit/Write/
#       MultiEdit/NotebookEdit record their file on the call; a shell call records the dirty files whose mtime falls
#       inside its run (git status before nothing, after once: ~0.2 s).
#     - learns each agent's ticket from what it runs: `tickets ticket working|close <ID>` and `git commit ... (<ID>)`
#       (sure), the Agent/Task prompt that spawned it (likely), `tickets ticket show|note <ID>` (a guess).
#     - refuses `tickets ticket close <ID>` from a session that doesn't hold the ticket's claim (ticket_work), or while
#       another live agent of this session works that ticket and this one works another; MINDATTIC_FORCE_CLOSE=1 in
#       the command overrides (only when the user said to close it).
#     - in a mesh (%APPDATA%\MindAttic\Mesh\database.json, M.ORCH-T2585) also refuses that close while another machine,
#       or another CLI on this one, holds the ticket's mesh_claims row (`orchestrator may-close`).
#     - mesh fencing (M.ORCH-T2632): the first time a session sees its claim's generation it records it (its own claim);
#       a close, commit or push of that ticket later refuses when the mesh's generation moved on (the lease lapsed and
#       was granted again). A mesh-claimed ticket whose check times out or can't reach the shared database is refused
#       (fails closed); MINDATTIC_MESH_OVERRIDE=1 in the command lets it through. Other tickets keep failing open with a
#       warning in mesh-close.log. `orchestrator claim <ID>` / `next --claim` from the session drops its record.
#     - refuses a `git push` whose unpushed commits carry a `Mesh-Claim:` trailer at a generation that is no longer
#       current, or that another machine now holds.
#     - refuses, while another agent is live in the checkout (M.ORCH-T2875), a command that rewrites the worktree or moves
#       HEAD apart from the index: git stash (but list/show), git reset --hard/--merge/--keep, git checkout-index, git
#       read-tree (unless GIT_INDEX_FILE points it at a private index and there's no -u), git symbolic-ref HEAD <ref>,
#       git update-ref HEAD or refs/heads/<current>, and git commit-tree then update-ref. MINDATTIC_REWRITE_OK=1 overrides.
#     - warns (never refuses) before an edit to a file another live ticket has uncommitted changes in.
#     - leaves a marker naming the agent behind each `git commit` so the git hook below knows who is committing.
#
#   git hook (`commit-gate.py git-commit-msg <msgfile>`, called by shared/hooks/commit-msg after the ticket check)
#     - sees exactly the paths being committed (GIT_INDEX_FILE: .git/index for a bare commit, next-index-*.lock for
#       `git commit -- <paths>`, index.lock for -a) and refuses the commit when one of them holds uncommitted changes
#       another agent made for a different, still-live ticket (open, and claimed or its agent seen lately).
#     - refuses a bare / -a commit that would take another live session's modified file, whatever its ticket: name
#       your paths (`git commit -m "..." -- <paths>`).
#     - warns on a bare commit while other agents are live in the checkout, and on a committed file that still has
#       unstaged hunks another agent touched (a mis-splice waiting to happen).
#     - when the real index differs from HEAD on files no live agent touched (M.ORCH-T2875): refuses the commit if any is
#       staged as an older commit's version (HEAD was moved without the index) and other agents are live in the checkout;
#       warns otherwise. MINDATTIC_REWRITE_OK=1 overrides; "Revert ..." commits are skipped.
#     - for an open mesh-claimed ticket, refuses a stale generation (as above) and stamps `Mesh-Claim: <ID> gen <n>`
#       into the commit's trailers.
#     - on success, clears the tracking of the committed paths.
#
# Overrides: MINDATTIC_SHARED_OK=<path>[,<path>...] or =all on the git commit lets those paths through (genuinely shared
# files); shared/hooks/commit-gate-shared.json and a repo's .agent/commit-gate-shared.json list paths that always pass
# (docs/USER_STORIES.md, the ticket and orchestrator databases). MINDATTIC_COMMIT_GATE=off turns the whole gate off.
#
# Fails open: any error allows the call or the commit (except the mesh fencing above, for mesh-claimed tickets). With no other live agent in the checkout nothing is ever
# refused, so a solo user is never blocked.
# Usage: python commit-gate.py [claude|codex|kimi|agy [event]]   (hook JSON on stdin)
#        python commit-gate.py git-commit-msg <msgfile>             (from the commit-msg hook; exit 3 = refuse)
import fnmatch, hashlib, json, os, re, sqlite3, subprocess, sys, time
from pathlib import Path

HERE = Path(__file__).resolve().parent
STATE_DIR = Path(os.environ.get("MINDATTIC_COMMIT_GATE_DIR") or (Path.home() / ".claude" / "session-context" / "commit-gate"))
WS = Path(os.environ.get("MINDATTIC_WORKSPACE") or HERE.parent.parent.parent)
TICKETS_DB = (os.environ.get("MINDATTIC_TICKETS_DB") or os.environ.get("MINDATTIC_WORKFLOW_DB")
              or str(WS / "MindAttic.Tickets" / "data" / "Tickets.db"))
SHARED_FILE = HERE / "commit-gate-shared.json"
LIVE_SECS = float(os.environ.get("MINDATTIC_COMMIT_GATE_LIVE_SECS") or 3 * 3600)  # an agent unseen this long isn't live
MARKER_SECS = 600            # a git commit's "who is committing" marker is good this long
KEEP_SECS = 3 * 24 * 3600    # state untouched this long is swept
LOG_MAX = 2 * 1024 * 1024    # a repo's touch log is compacted past this
MESH_CHECK_SECS = float(os.environ.get("MINDATTIC_MESH_CHECK_SECS") or 15)  # `orchestrator may-close` past this: unreachable
REFUSE_EXIT = 3             # commit-msg refuses only on this code; a crash (1) or anything else lets the commit through

ID = r"[A-Z][A-Z0-9]*(?:\.[A-Z0-9][A-Z0-9]*)*-T[0-9]+"
ID_RX = re.compile(r"\b(" + ID + r")\b")
SURE, LIKELY, GUESS = 3, 2, 1

def now():
    return time.time()

def safe(name):
    return re.sub(r"[^A-Za-z0-9_.-]", "_", str(name or ""))[:120]

def first_str(*values):
    for v in values:
        if isinstance(v, str) and v.strip():
            return v.strip()
    return None

# ---- paths and repos -----------------------------------------------------------------------------------------------

def native(path):
    # Git Bash's /d/Projects/... is D:/Projects/...
    return re.sub(r"^/([a-zA-Z])(?=/|$)", r"\1:", str(path or "").strip().strip("\"'"))

def repo_root(path):
    try:
        p = Path(native(path)).resolve()
        if p.is_file() or not p.exists():
            p = p.parent
        while p and p != p.parent:
            if (p / ".git").exists():
                return p
            p = p.parent
    except Exception:
        pass
    return None

def repo_key(root):
    s = str(root).replace("\\", "/").rstrip("/").lower()
    return safe(Path(s).name) + "-" + hashlib.md5(s.encode("utf-8")).hexdigest()[:8]

def rel_in(root, path):
    try:
        return Path(native(path)).resolve().relative_to(Path(root).resolve()).as_posix()
    except Exception:
        return None

# The CLI hooks and commit-msg are allowed 300 s: a short limit here only switched the gate off on a busy PC (MAT-T804).
GIT_SECS = 45

def git(root, *args, timeout=GIT_SECS, env=None):
    r = subprocess.run(["git", "-C", str(root)] + list(args), capture_output=True, timeout=timeout, env=env)
    if r.returncode != 0:
        raise RuntimeError("git " + " ".join(args) + " failed")
    return r.stdout.decode("utf-8", errors="replace")

def zlist(text):
    return [p for p in text.split("\0") if p]

# ---- state ---------------------------------------------------------------------------------------------------------

def read_json(p, default=None):
    try:
        return json.loads(Path(p).read_text(encoding="utf-8"))
    except Exception:
        return default

def write_json(p, value):
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    tmp = Path(str(p) + "." + str(os.getpid()) + ".tmp")
    tmp.write_text(json.dumps(value), encoding="utf-8")
    for i in range(20):   # Windows: a reader or scanner holding p for a moment makes the replace fail; retry briefly
        try:
            os.replace(tmp, p)
            return
        except PermissionError:
            if i == 19:
                raise
            time.sleep(0.02)

class locked:
    """`with locked(p):` holds <p>.lock (O_EXCL) around a read-modify-write of p, so parallel hooks don't lose each
    other's entries. Waits up to ~5 s; a lock older than 10 s is a dead hook's and is broken. On timeout it goes ahead
    unlocked (fail open: a lost entry beats a stuck CLI)."""
    def __init__(self, p, wait=5.0, stale=10.0):
        self.lock, self.wait, self.stale, self.fd = str(p) + ".lock", wait, stale, None
    def __enter__(self):
        try:
            STATE_DIR.mkdir(parents=True, exist_ok=True)
        except Exception:
            pass
        deadline = now() + self.wait
        while True:
            try:
                self.fd = os.open(self.lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
                return self
            except (FileExistsError, PermissionError):   # Windows: a lock being deleted right now is PermissionError
                try:
                    if now() - os.stat(self.lock).st_mtime > self.stale:
                        os.unlink(self.lock)
                        continue
                except Exception:
                    pass
            except Exception:
                return self   # can't lock here at all: go ahead
            if now() >= deadline:
                return self
            time.sleep(0.01)
    def __exit__(self, *exc):
        if self.fd is not None:
            try:
                os.close(self.fd)
            except Exception:
                pass
            try:
                os.unlink(self.lock)
            except Exception:
                pass
        return False

def actor_key(sid, agent):
    return f"{sid or '?'}/{agent or 'main'}"

def actor_path(sid, agent):
    return STATE_DIR / f"actor-{safe(sid)}--{safe(agent or 'main')}.json"

def load_actor(sid, agent):
    return read_json(actor_path(sid, agent), None) or {"sid": sid, "agent": agent, "ticket": None, "strength": 0}

def save_actor(a):
    a.pop("ended", None)   # it is acting again: a resumed session, or a subagent sent another message
    a["seen"] = now()
    write_json(actor_path(a.get("sid"), a.get("agent")), a)

def all_actors():
    out = {}
    try:
        for f in STATE_DIR.glob("actor-*.json"):
            a = read_json(f)
            if isinstance(a, dict):
                out[actor_key(a.get("sid"), a.get("agent"))] = a
    except Exception:
        pass
    return out

def actor_live(a, t=None):
    return bool(a) and not a.get("ended") and (t or now()) - float(a.get("seen") or 0) <= LIVE_SECS

def log_path(root):
    return STATE_DIR / f"touch-{repo_key(root)}.jsonl"

def append_events(root, events):
    if not events:
        return
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    p = log_path(root)
    data = "".join(json.dumps(e, separators=(",", ":")) + "\n" for e in events)
    with locked(p):   # compact()'s replace would drop an append made between its read and its replace
        with open(p, "a", encoding="utf-8") as f:
            f.write(data)
        try:
            if p.stat().st_size > LOG_MAX:
                compact(p)
        except Exception:
            pass

def compact(p):
    cutoff = now() - KEEP_SECS
    keep = [e for e in read_events_file(p) if float(e.get("at") or 0) >= cutoff]
    tmp = Path(str(p) + "." + str(os.getpid()) + ".tmp")
    tmp.write_text("".join(json.dumps(e, separators=(",", ":")) + "\n" for e in keep), encoding="utf-8")
    os.replace(tmp, p)

def read_events_file(p):
    out = []
    try:
        with open(p, "r", encoding="utf-8", errors="replace") as f:
            for line in f:
                try:
                    e = json.loads(line)
                    if isinstance(e, dict):
                        out.append(e)
                except Exception:
                    continue
    except Exception:
        pass
    return out

def touches(root):
    """{path: [touch events after that path's last clear]}"""
    by = {}
    for e in read_events_file(log_path(root)):
        p = e.get("p")
        if not p:
            continue
        if e.get("k") == "clear":   # "own": only the committer's touches, the file still holds another agent's hunks
            by[p] = [x for x in by.get(p, []) if float(x.get("at") or 0) > float(e.get("at") or 0)
                     or (e.get("own") and actor_key(x.get("s"), x.get("a")) != actor_key(e.get("s"), e.get("a")))]
        elif e.get("k") == "touch":
            by.setdefault(p, []).append(e)
    return by

def sweep():
    try:
        cutoff = now() - KEEP_SECS
        for f in STATE_DIR.glob("*"):
            if f.is_file() and f.stat().st_mtime < cutoff:
                f.unlink()
    except Exception:
        pass

# ---- tickets -------------------------------------------------------------------------------------------------------

_tdb = {}
def ticket_row(tid):
    """(status, claim_session, claim_login) for a ticket; None when it can't be read."""
    if not tid:
        return None
    if tid in _tdb:
        return _tdb[tid]
    row = None
    try:
        db = sqlite3.connect(Path(os.path.abspath(TICKETS_DB)).as_uri() + "?mode=ro", uri=True, timeout=2)
        try:
            t = db.execute("SELECT status FROM tickets WHERE id = ? COLLATE NOCASE", (tid,)).fetchone()
            w = None
            try:
                w = db.execute("SELECT session, login FROM ticket_work WHERE ticket_id = ? COLLATE NOCASE", (tid,)).fetchone()
            except Exception:
                pass
            if t:
                row = (t[0], (w[0] if w else None) or None, (w[1] if w else None) or None)
        finally:
            db.close()
    except Exception:
        row = None
    _tdb[tid] = row
    return row

CONTAINER_LEVELS = ("epic", "feature", "story")

def ticket_container(tid):
    """Why an open ticket is a container (its level:epic/feature/story label, or its open part-of children), or None:
    a leaf, closed, unknown, or the database can't be read (fails open). Only leaf tasks are worked (MAT-T581)."""
    try:
        db = sqlite3.connect(Path(os.path.abspath(TICKETS_DB)).as_uri() + "?mode=ro", uri=True, timeout=2)
        try:
            t = db.execute("SELECT status FROM tickets WHERE id = ? COLLATE NOCASE", (tid,)).fetchone()
            if not t or str(t[0]).lower() != "open":
                return None
            for (label,) in db.execute("SELECT label FROM ticket_labels WHERE ticket_id = ? COLLATE NOCASE", (tid,)):
                lv = str(label).lower()
                if lv.startswith("level:") and lv[6:] in CONTAINER_LEVELS:
                    return lv
            kids = db.execute("SELECT COUNT(*) FROM links l JOIN tickets c ON c.id = l.from_id COLLATE NOCASE "
                              "WHERE l.kind = 'part-of' AND l.to_id = ? COLLATE NOCASE AND lower(c.status) = 'open'",
                              (tid,)).fetchone()
            if kids and kids[0]:
                return f"{kids[0]} open child ticket(s)"
        finally:
            db.close()
    except Exception:
        return None
    return None

# Subagent roles that only read or plan: they may be pointed at a story, feature or epic.
READ_ONLY_AGENTS = {"explore", "plan", "planner", "researcher", "reviewer", "architect", "analyst",
                    "claude-code-guide", "web-fetch", "statusline-setup"}

def ticket_open(tid):
    r = ticket_row(tid)
    return r is None or r[0] == "open"   # unknown counts as open: fail toward protecting the other agent's work

def ticket_live(tid, actors):
    """An open ticket that is claimed (ticket_work) or that a live agent works."""
    r = ticket_row(tid)
    if r is not None and r[0] != "open":
        return False
    if r is not None and (r[1] or r[2]):
        return True
    return any(a.get("ticket") == tid and actor_live(a) for a in actors.values())

def learn_ticket(a, tid, strength):
    """Sets an agent's ticket when the new evidence is at least as strong, or its current ticket is closed."""
    if not tid:
        return False
    cur = a.get("ticket")
    if cur == tid:
        if strength > int(a.get("strength") or 0):
            a["strength"] = strength
            return True
        return False
    if not cur or strength >= int(a.get("strength") or 0) or not ticket_open(cur):
        a["ticket"], a["strength"] = tid, strength
        return True
    return False

# ---- shared allow-list ---------------------------------------------------------------------------------------------

def shared_globs(root):
    globs = []
    for f in (SHARED_FILE, Path(root) / ".agent" / "commit-gate-shared.json"):
        data = read_json(f, {}) or {}
        globs += [g for g in (data.get("shared") or []) if isinstance(g, str)]
    return globs

def is_shared(path, globs, ok):
    if ok == "all" or path in ok:
        return True
    return any(fnmatch.fnmatch(path, g) or fnmatch.fnmatch(Path(path).name, g) for g in globs)

def override_paths():
    v = (os.environ.get("MINDATTIC_SHARED_OK") or "").strip()
    if v.lower() in ("1", "all", "true", "yes", "*"):
        return "all"
    out = set()
    for p in v.split(","):
        p = p.strip().replace("\\", "/")
        while p.startswith("./"):
            p = p[2:]
        if p:
            out.add(p)
    return out

# ---- reading a shell command ---------------------------------------------------------------------------------------

def command_of(tool_input):
    if not isinstance(tool_input, dict):
        return None
    for key in ("command", "cmd", "script"):
        v = tool_input.get(key)
        if isinstance(v, list):
            v = " ".join(str(x) for x in v)
        if isinstance(v, str) and v.strip():
            return v
    return None

def strip_bodies(command):
    c = re.sub(r"<<-?\s*([\"']?)(\w+)\1[^\n]*\n.*?\n\s*\2\s*(?=\n|$)", "\n", command, flags=re.S)
    return re.sub(r"@([\"'])\s*\n.*?\n\1@", "\n", c, flags=re.S)

def segments(command):
    return [s.strip() for s in re.split(r"[;\n|]|&&|\|\|", strip_bodies(command)) if s.strip()]

QUOTED_RX = re.compile(r"\"[^\"]*\"|'[^']*'")
QUOTED_KEEP_RX = re.compile(r"(?:^|[\\/])(?:tickets|workflow|orchestrator|git)(?:\.exe)?$|^" + ID + r"$|\$\(", re.I)
RUNS_TEXT_RX = re.compile(r"(?:\s-l?c|\s/c|\s-Command|\beval|\biex|\bInvoke-Expression)\s*$", re.I)

def bare_text(command):
    """The command with quoted text blanked, so a note or commit message that mentions `tickets ticket close X` isn't read as
    running it. Kept: a quoted program path or ticket ID, text holding $(...), and text handed to a shell (-c, eval)."""
    body = strip_bodies(command)
    def blank(m):
        inner = m.group(0)[1:-1]
        if QUOTED_KEEP_RX.search(inner) or RUNS_TEXT_RX.search(body[:m.start()]):
            return m.group(0)
        return m.group(0)[0] + " " * len(inner) + m.group(0)[0]
    return QUOTED_RX.sub(blank, body)

TICKETS_CMD = r"(?:^|[\s&\"'(/\\])(?:tickets|workflow)(?:\.exe)?[\"']?\s+ticket\s+"
OPTIONS = r"""(?:--[\w-]+(?:(?:=|\s+)(?:"[^"]*"|'[^']*'|[^\s"']+))?\s+)*["']?"""   # options may come before the ID
CLOSE_RX = re.compile(TICKETS_CMD + r"close\s+" + OPTIONS + "(" + ID + r")", re.I)
SURE_RX = re.compile(TICKETS_CMD + r"(?:working|close)\s+" + OPTIONS + "(" + ID + r")", re.I)
GUESS_RX = re.compile(TICKETS_CMD + r"(?:show|note)\s+" + OPTIONS + "(" + ID + r")", re.I)
GIT_COMMIT_RX = re.compile(r"(?:^|[\s&\"'(])git(?:\.exe)?[\"']?(?:\s+(?:-C\s+(?:\"[^\"]*\"|'[^']*'|\S+)|-c\s+\S+|--\S+))*\s+commit\b", re.I)
SUBJECT_ID_RX = re.compile(r"\((" + ID + r")\)")
MSG_ARG_RX = re.compile(r"""(?:^|\s)(?:-m|--message)(?:=|\s*)(?:"((?:[^"\\]|\\.)*)"|'([^']*)'|@'[^\S\n]*\n(.*?)\n'@|@"[^\S\n]*\n(.*?)\n"@)""", re.S)
FORCE_CLOSE_RX = re.compile(r"MINDATTIC_FORCE_CLOSE\s*=\s*['\"]?(?:1|true|yes)\b", re.I)
MESH_OVERRIDE_RX = re.compile(r"MINDATTIC_MESH_OVERRIDE\s*=\s*['\"]?(?:1|true|yes)\b", re.I)
GIT_PUSH_RX = re.compile(r"(?:^|[\s&\"'(])git(?:\.exe)?[\"']?(?:\s+(?:-C\s+(?:\"[^\"]*\"|'[^']*'|\S+)|-c\s+\S+|--\S+))*\s+push\b", re.I)
CLAIM_CMD_RX = re.compile(r"(?:^|[\s&\"'(/\\])orchestrator(?:\.exe)?[\"']?\s+(?:claim\s+(" + ID + r")|next\b[^;&|\n]*--claim)", re.I)
MESH_TRAILER = "Mesh-Claim"

def commit_subject_id(command):
    """The ticket a `git commit` records: like commit-msg, the last (ID) on the subject (first line of the first -m)."""
    gm = GIT_COMMIT_RX.search(command)
    vm = MSG_ARG_RX.search(command, gm.end() if gm else 0)
    if vm:
        value = next(g for g in vm.groups() if g is not None)
        if re.match(r"\$\(\s*cat\s*<<", value):
            value = value.split("\n", 1)[1] if "\n" in value else ""
        subject = next((l for l in value.splitlines() if l.strip()), "")
        ids = SUBJECT_ID_RX.findall(subject)
        if ids:
            return ids[-1].upper()
    sm = SUBJECT_ID_RX.search(command)
    return sm.group(1).upper() if sm else None

def dirs_named(command, cwd):
    """The folders a command works in: cwd, each `cd <dir>`, each `git -C <dir>`, each `Set-Location <dir>`."""
    out = [cwd] if cwd else []
    for m in re.finditer(r"(?:^|[;&|\n]\s*|\s)(?:cd|pushd|Set-Location|sl)\s+(?:-LiteralPath\s+|-Path\s+|/d\s+)?(\"[^\"]+\"|'[^']+'|[^\s;&|]+)", command, re.I):
        out.append(m.group(1))
    for m in re.finditer(r"\bgit(?:\.exe)?[\"']?\s+-C\s+(\"[^\"]+\"|'[^']+'|\S+)", command, re.I):
        out.append(m.group(1))
    return [native(d) for d in out]

def repos_named(command, cwd):
    roots, seen = [], set()
    base = Path(native(cwd)) if cwd else None
    for d in dirs_named(command, cwd):
        try:
            p = Path(d)
            if not p.is_absolute() and base is not None:
                p = base / p
            r = repo_root(p)
        except Exception:
            r = None
        if r is not None and str(r).lower() not in seen:
            seen.add(str(r).lower())
            roots.append(r)
    return roots[:4]

# ---- CLI hook ------------------------------------------------------------------------------------------------------

def deny(provider, event, reason):
    if provider == "agy":
        return {"decision": "deny", "reason": reason}
    return {"hookSpecificOutput": {"hookEventName": event or "PreToolUse", "permissionDecision": "deny",
                                   "permissionDecisionReason": reason}}

def note(provider, event, text):
    if provider == "agy":
        return None
    return {"hookSpecificOutput": {"hookEventName": event or "PreToolUse", "additionalContext": text}}

def describe(a):
    if not a:
        return "another agent"
    who = f"session {a.get('sid') or '?'}"
    if a.get("agent"):
        who += f", subagent {a.get('agent')}"
    return who

def foreign_live(root, path, me, my_ticket, actors, t=None):
    """The live other-ticket touches on one path: [(actor, ticket)], ticket None when unknown."""
    out = []
    for e in touches(root).get(path, []):
        k = actor_key(e.get("s"), e.get("a"))
        if k == me:
            continue
        a = actors.get(k)
        tid = e.get("t") or (a or {}).get("ticket")
        if tid and tid == my_ticket:
            continue
        if tid and ticket_live(tid, actors):
            out.append((a or {"sid": e.get("s"), "agent": e.get("a")}, tid))
        elif not tid and actor_live(a, t):
            out.append((a, None))
    return out

def mesh_configured():
    appdata = os.environ.get("APPDATA")
    return bool(os.environ.get("MINDATTIC_MESH_SQLSERVER")
                or (appdata and (Path(appdata) / "MindAttic" / "Mesh" / "database.json").is_file()))

def mesh_warn(text):
    try:
        STATE_DIR.mkdir(parents=True, exist_ok=True)
        with open(STATE_DIR / "mesh-close.log", "a", encoding="utf-8") as f:
            f.write(time.strftime("%Y-%m-%dT%H:%M:%S") + " " + text + "\n")
    except Exception:
        pass

def mesh_ask(tid, sid):
    """Asks `orchestrator may-close` about tid for this session: (state, generation, epoch, text). state is "none" outside
    a mesh, "ok" (generation None when the mesh never claimed it, or an older orchestrator that doesn't print one), "held"
    (another machine, or another CLI here, holds the claim; text says who), "down" (timed out or the shared database is
    unreachable) or "error" (no orchestrator, or it failed some other way)."""
    if not mesh_configured():
        return "none", None, None, ""
    args = ["orchestrator", "may-close", tid] + (["--session", sid] if sid else [])
    try:
        r = subprocess.run(args, capture_output=True, text=True, timeout=MESH_CHECK_SECS)
    except subprocess.TimeoutExpired:
        return "down", None, None, f"no answer within {MESH_CHECK_SECS:g} s"
    except Exception as e:
        return "error", None, None, str(e)
    out = (r.stdout or "").strip()
    g = re.search(r"\bgeneration (\d+)", out)
    e = re.search(r"\bepoch (\d+)", out)
    gen, epoch = (int(g.group(1)) if g else None), (int(e.group(1)) if e else None)
    if r.returncode == 2:
        return "held", gen, epoch, out or f"{tid} is claimed elsewhere in the mesh"
    if r.returncode == 3:
        return "down", None, None, out or "the shared mesh database is unreachable"
    if r.returncode != 0:
        return "error", None, None, f"exited {r.returncode} ({out or (r.stderr or '').strip()})"
    return "ok", gen, epoch, out

def own_claims_path(sid):
    return STATE_DIR / f"mesh-gen-{safe(sid)}.json"

def own_claim(sid, tid):
    """The generation (and epoch) this session first saw its claim on tid at: {"gen": n, "epoch": e}, or None."""
    if not sid:
        return None
    c = (read_json(own_claims_path(sid), {}) or {}).get(tid)
    return c if isinstance(c, dict) and isinstance(c.get("gen"), int) else None

def keep_own_claim(sid, tid, gen, epoch):
    p = own_claims_path(sid)
    with locked(p):
        claims = read_json(p, {}) or {}
        claims[tid] = {"gen": gen, "epoch": epoch, "at": now()}
        write_json(p, claims)

def drop_own_claims(sid, tid=None):
    p = own_claims_path(sid)
    with locked(p):
        claims = read_json(p, {}) or {}
        if tid:
            claims.pop(tid, None)
        else:
            claims = {}
        write_json(p, claims)

def mesh_claimed(tid, sid):
    """Whether tid counts as mesh-claimed when the mesh can't be asked: this session recorded a generation for it, or the
    ticket database holds a claim on it (in a mesh every local claim is claimed on the mesh too)."""
    if own_claim(sid, tid):
        return True
    row = ticket_row(tid)
    return bool(row and row[0] == "open" and (row[1] or row[2]))

def mesh_override(command=""):
    return bool(MESH_OVERRIDE_RX.search(command or "")) or \
        (os.environ.get("MINDATTIC_MESH_OVERRIDE") or "").lower() in ("1", "true", "yes")

OVERRIDE_HOW = ("If the owner says to go ahead anyway, rerun with MINDATTIC_MESH_OVERRIDE=1 in front of the command "
                "(Bash: MINDATTIC_MESH_OVERRIDE=1 <command>; PowerShell: $env:MINDATTIC_MESH_OVERRIDE=1; <command>).")

def down_refusal(tid, what, detail):
    return (f"COMMIT GATE (M.ORCH-T2632): {what} refused. {tid} is mesh-claimed and the mesh check got no answer "
            f"({detail}), so the gate fails closed: a lease this machine can't renew may already be another machine's. "
            "Retry once the shared database answers. " + OVERRIDE_HOW)

def stale_refusal(tid, what, mine, gen):
    return (f"COMMIT GATE (M.ORCH-T2632): {what} refused. This claim on {tid} is generation {mine}, but the mesh's claim is "
            f"now generation {gen}: the lease lapsed and was granted again, so this work is stale and may clash with work "
            f"done since. Pull, check what changed, and claim it again (orchestrator claim {tid}) before going on. "
            + OVERRIDE_HOW)

def gen_text(gen, epoch):
    return f"{gen}" + (f" epoch {epoch}" if epoch is not None else "")

def mesh_fence(tid, sid, what, by_session=True):
    """Checks a close or commit of tid by session sid against the mesh claim (M.ORCH-T2585, M.ORCH-T2632).
    Returns (refusal, held_text, stamp): refusal when the claim is stale or the check fails closed, held_text when another
    machine (or, by_session, another CLI here) holds it, stamp = (generation, epoch) for a mesh-claimed ticket this session
    may go on with. The generation compared is this session's own record of its claim, taken the first time it saw it."""
    state, gen, epoch, text = mesh_ask(tid, sid if by_session else None)
    if state == "held":
        return None, text, None
    if state == "down":
        if mesh_claimed(tid, sid):
            return down_refusal(tid, what, text), None, None
        mesh_warn(f"{tid}: mesh check got no answer ({text}); not mesh-claimed here, {what} allowed")
        return None, None, None
    if state == "error":
        mesh_warn(f"{tid}: mesh check couldn't run ({text}); {what} allowed")
        return None, None, None
    if state != "ok" or gen is None:
        return None, None, None
    mine = own_claim(sid, tid)
    if mine is not None:
        moved = mine["gen"] != gen or (mine.get("epoch") is not None and epoch is not None and mine["epoch"] != epoch)
        if moved:
            return stale_refusal(tid, what, gen_text(mine["gen"], mine.get("epoch")), gen_text(gen, epoch)), None, None
    elif sid and not re.search(r"\breleased\b", text):
        keep_own_claim(sid, tid, gen, epoch)
    return None, None, (gen, epoch)

def unpushed_trailers(root):
    """{ticket: {(generation, epoch)}} from the Mesh-Claim trailers of the commits a push would send."""
    out = {}
    for base in ("@{upstream}", "origin/main", "origin/master"):
        try:
            text = git(root, "log", f"--format=%(trailers:key={MESH_TRAILER},valueonly)", f"{base}..HEAD")
        except Exception:
            continue
        for line in text.splitlines():
            m = re.match(r"\s*(" + ID + r")\s+gen\s+(\d+)(?:\s+epoch\s+(\d+))?", line)
            if m:
                out.setdefault(m.group(1).upper(), set()).add((int(m.group(2)), int(m.group(3)) if m.group(3) else None))
        return out
    return out

def push_guard(command, repos):
    """Why a `git push` is refused: one of the commits it sends is stamped with a mesh claim that has since moved on (another
    machine holds it, or its generation changed), or the mesh can't be asked about one. Closed tickets aren't checked."""
    if not GIT_PUSH_RX.search(bare_text(command)) or mesh_override(command) or not mesh_configured():
        return None
    for root in repos:
        for tid, stamps in list(unpushed_trailers(root).items())[:6]:
            row = ticket_row(tid)
            if row is not None and row[0] != "open":
                continue
            state, gen, epoch, text = mesh_ask(tid, None)
            if state == "held":
                return (f"COMMIT GATE (M.ORCH-T2632): push refused. A commit in it is stamped with this machine's claim on "
                        f"{tid}, but {text}. Don't push that work; the holder carries the ticket now. " + OVERRIDE_HOW)
            if state == "down":
                return down_refusal(tid, "push", text)
            if state == "error":
                mesh_warn(f"{tid}: mesh push check couldn't run ({text}); push allowed")
                continue
            if gen is None:
                continue
            for g, e in stamps:
                if g != gen or (e is not None and epoch is not None and e != epoch):
                    return stale_refusal(tid, "push", gen_text(g, e), gen_text(gen, epoch))
    return None

def close_guard(command, sid, agent, me_actor, actors):
    if FORCE_CLOSE_RX.search(command):
        return None
    for seg in segments(bare_text(command)):
        m = CLOSE_RX.search(seg)
        if not m:
            continue
        tid = m.group(1).upper()
        row = ticket_row(tid)
        if row is not None and row[0] != "open":
            continue
        claim_sid = row[1] if row else None
        if claim_sid and sid and claim_sid != sid:
            return (f"COMMIT GATE (M.ORCH-T1530): {tid} is claimed by session {claim_sid}"
                    + (f" ({row[2]})" if row and row[2] else "") + f", not this one ({sid}). Only the session holding a "
                    "ticket's claim closes it; closing it here would end another agent's work out from under it. Close your "
                    "own ticket instead. If the user told you to close this one anyway, rerun the command with "
                    "MINDATTIC_FORCE_CLOSE=1 in front of it (Bash: MINDATTIC_FORCE_CLOSE=1 tickets ticket close ...; "
                    "PowerShell: $env:MINDATTIC_FORCE_CLOSE=1; tickets ticket close ...).")
        refusal, held, _ = (None, None, None) if mesh_override(command) else mesh_fence(tid, sid, "close")
        if refusal:
            return refusal
        if held:
            return (f"COMMIT GATE (M.ORCH-T2585): {held}. Closing it here would end that work out from under it; commit or "
                    "drop your work instead. If the user told you to close this one anyway, rerun the command with "
                    "MINDATTIC_FORCE_CLOSE=1 in front of it.")
        mine = me_actor.get("ticket")
        if mine == tid:
            continue
        if row is not None:
            continue   # the ticket database has a definitive claim (or none, e.g. cleared): defer to it over any guess
        others = [a for k, a in actors.items() if k != actor_key(sid, agent) and a.get("ticket") == tid
                  and int(a.get("strength") or 0) >= LIKELY and actor_live(a)]
        if others and mine and int(me_actor.get("strength") or 0) >= LIKELY:
            return (f"COMMIT GATE (M.ORCH-T1530): {tid} is being worked by {describe(others[0])}, and this agent works "
                    f"{mine}. Close your own ticket ({mine}); {tid} is closed by the agent working it. If the user told you "
                    "to close it anyway, rerun with MINDATTIC_FORCE_CLOSE=1 in front of the command.")
    return None

EDIT_TOOLS = ("Edit", "Write", "MultiEdit", "NotebookEdit", "edit", "write_file", "replace")

AGY_TOOLS = {"run_command": "Bash", "write_to_file": "Write", "replace_file_content": "Edit",
             "multi_replace_file_content": "MultiEdit"}

def agy_call(call):
    """agy's toolCall {name, args} as a tool name and input in the shape the other CLIs send."""
    args = dict(call.get("args")) if isinstance(call.get("args"), dict) else {}
    if args.get("CommandLine"):
        args.setdefault("command", args["CommandLine"])
    if args.get("TargetFile"):
        args.setdefault("file_path", args["TargetFile"])
    name = str(call.get("name") or "")
    return AGY_TOOLS.get(name, name), args

def edit_target(tin):
    fp = first_str(tin.get("file_path"), tin.get("notebook_path"), tin.get("path"), tin.get("absolute_path"))
    root = repo_root(fp) if fp else None
    rel = rel_in(root, fp) if root else None
    return root, rel

def is_clean(root, rel):
    try:
        return not git(root, "status", "--porcelain=v1", "--", rel).strip()
    except Exception:
        return False

def record_touch(root, rel, sid, agent, a):
    tid = a.get("ticket") if int(a.get("strength") or 0) >= SURE else None
    append_events(root, [{"k": "touch", "p": rel, "s": sid, "a": agent, "t": tid, "at": now()}])

def bash_mark(data):
    tu = first_str(data.get("tool_use_id"), data.get("toolUseId"))
    if tu:
        return STATE_DIR / f"bash-{safe(tu)}.json"
    return None

READ_ONLY_FIRST = re.compile(r"^(?:git|tickets|workflow|orchestrator|ls|dir|cat|type|head|tail|grep|rg|find|echo|pwd|"
                             r"Get-ChildItem|Get-Content|Select-String|Test-Path|Write-Output|Write-Host|wc|which|where)(?:\.exe)?\b", re.I)

HEREDOC_RX = re.compile(r"<<-?\s*([\"']?)(\w+)\1([^\n]*)\n.*?\n\s*\2\s*(?=\n|$)", re.S)
REDIRECT_RX = re.compile(r">>?\|?[ \t]*(&[\d-]|[^\s;|&<>()]+)")
NO_FILE_RX = re.compile(r"^(?:&[\d-]|/dev/(?:null|stdout|stderr|tty|fd/\d+)|\$null|nul)$", re.I)
FIND_WRITES_RX = re.compile(r"^find(?:\.exe)?\b.*\s-(?:exec|execdir|ok|okdir|delete|fprint|fprint0|fprintf|fls)\b", re.I | re.S)
GIT_WRITES = ("apply", "mv", "checkout", "restore")

def writes_files(command):
    """A redirect to a real file, a find that runs or deletes, or a git subcommand that writes the worktree."""
    # Heredoc bodies go but the rest of the opening line stays (`cat <<EOF > f`); quoted text is filled, so a ">" in it doesn't count.
    bare = QUOTED_RX.sub(lambda m: m.group(0)[0] + "x" * (len(m.group(0)) - 2) + m.group(0)[0],
                         strip_bodies(HEREDOC_RX.sub(r"\3\n", command)))
    if any(not NO_FILE_RX.match(t) for t in REDIRECT_RX.findall(bare)):
        return True
    for seg in segments(bare):
        m = GIT_SEG_RX.match(seg)
        if FIND_WRITES_RX.match(seg) or (m and m.group(2).lower() in GIT_WRITES):
            return True
    return False

def read_only(command):
    """A call that only reads (or only runs git/tickets): no need to look for files it wrote."""
    if writes_files(command):
        return False
    segs = [s for s in segments(command) if not re.match(r"^(?:cd|pushd|popd|Set-Location)\b", s, re.I)]
    return bool(segs) and all(READ_ONLY_FIRST.match(s) for s in segs)

def drop_marks(sid, agent=None):
    """Removes the running-shell marks of an agent that has ended (every agent of the session without one): a call that was
    denied or interrupted never gets the PostToolUse that removes its own."""
    for f in STATE_DIR.glob("bash-*.json"):
        o = read_json(f)
        if isinstance(o, dict) and o.get("sid") == sid and (agent is None or o.get("agent") == agent):
            try:
                f.unlink()
            except Exception:
                pass

def attribute_shell(data, sid, agent, a, actors):
    mark = bash_mark(data)
    m = read_json(mark, None) if mark else None
    if mark:
        try:
            mark.unlink()
        except Exception:
            pass
    if not m:
        return
    command, start, end = m.get("command") or "", float(m.get("start") or 0), now()
    if read_only(command):
        return
    others = []
    try:
        for f in STATE_DIR.glob("bash-*.json"):
            o = read_json(f)
            # A mark older than half an hour is a call whose PostToolUse never came (interrupted): not running now.
            if o and actor_key(o.get("sid"), o.get("agent")) != actor_key(sid, agent) and end - float(o.get("start") or 0) <= 1800:
                others.append((float(o.get("start") or 0), {str(Path(r)).lower() for r in (o.get("repos") or [])}))
    except Exception:
        pass
    for root in [Path(r) for r in (m.get("repos") or [])]:
        try:
            dirty = zlist(git(root, "status", "--porcelain=v1", "-z", "-uall"))
        except Exception:
            continue
        log = touches(root)
        here = [t for t, repos in others if str(root).lower() in repos]   # a call in some other repo can't have written this
        events, i = [], 0
        while i < len(dirty):
            entry = dirty[i]
            i += 1
            code, rel = entry[:2], entry[3:]
            if code[0] in "RC" and i < len(dirty):
                i += 1   # rename/copy: the next field is the old path
            if not rel or rel.endswith("/"):
                continue
            try:
                mt = (root / rel).stat().st_mtime
            except Exception:
                continue   # deleted: no mtime to place it by
            if not (start - 2 <= mt <= end + 2):
                continue
            if any(s <= mt + 2 for s in here):
                continue   # another agent's shell call ran then too: can't tell whose it is
            if any(actor_key(e.get("s"), e.get("a")) != actor_key(sid, agent) and abs(float(e.get("at") or 0) - mt) <= 3
                   for e in log.get(rel, [])):
                continue   # another agent edited it just then
            tid = a.get("ticket") if int(a.get("strength") or 0) >= SURE else None
            events.append({"k": "touch", "p": rel, "s": sid, "a": agent, "t": tid, "at": mt, "via": "shell"})
        append_events(root, events[:2000])

# ---- checkout rewrites (M.ORCH-T2875) ------------------------------------------------------------------------------

REWRITE_OK_RX = re.compile(r"MINDATTIC_REWRITE_OK\s*=\s*['\"]?(?:1|true|yes)\b", re.I)
GIT_SEG_RX = re.compile(r"""^(?:[A-Za-z_][A-Za-z0-9_]*=(?:"[^"]*"|'[^']*'|\S*)\s+)*(?:\$?[A-Za-z_][\w:]*\s*=\s*)?(?:\$\(\s*|xargs\s+|&\s*)?["']?(?:[^\s"']*[/\\])?git(?:\.exe)?["']?"""
                        r"""((?:\s+(?:-C\s+(?:"[^"]*"|'[^']*'|\S+)|-c\s+\S+|--[\w-]+(?:=\S+)?))*)\s+([\w-]+)(.*)$""", re.I | re.S)
INDEX_ENV_RX = re.compile(r"(?:^|\s|\$env:)GIT_INDEX_FILE\s*=", re.I)

def rewrite_ok(command=""):
    return bool(REWRITE_OK_RX.search(command or "")) or \
        (os.environ.get("MINDATTIC_REWRITE_OK") or "").lower() in ("1", "true", "yes")

def quiet_quotes(command):
    """The command with separators inside quotes blanked, so a message like -m "x; git stash" isn't read as a command."""
    return re.sub(r"\"[^\"\n]*\"|'[^'\n]*'", lambda m: re.sub(r"[;|&\n]", " ", m.group(0)), command)

def current_branch(root):
    try:
        return git(root, "symbolic-ref", "-q", "--short", "HEAD").strip() or None
    except Exception:
        return None

def segment_roots(command, cwd):
    """For each of the command's segments, the repo a git call there works in: its own -C, else the last cd, else cwd.
    False: in no repo; None: can't tell (a variable in the path)."""
    def under(base, d):
        d = native(d)
        if base is None or re.search(r"[$`%]", d):
            return None if not Path(d).is_absolute() or re.search(r"[$`%]", d) else Path(d)
        return Path(d) if Path(d).is_absolute() else base / d
    cur, out = (Path(native(cwd)) if cwd else None), []
    for seg in segments(quiet_quotes(command)):
        m = re.match(r"^(?:cd|pushd|Set-Location|sl)\s+(?:-LiteralPath\s+|-Path\s+|/d\s+)?(\"[^\"]+\"|'[^']+'|\S+)", seg, re.I)
        if m:
            cur = under(cur, m.group(1))
        at = cur
        g = GIT_SEG_RX.match(seg)
        for c in re.findall(r"\s-C\s+(\"[^\"]*\"|'[^']*'|\S+)", g.group(1)) if g else []:
            at = under(at, c)
        out.append(None if at is None or (g and re.search(r"--(?:git-dir|work-tree)", g.group(1))) else (repo_root(at) or False))
    return out

def rewrite_reasons(command, branch_of=lambda i: None):
    """Yields (segment number, what it does) for each part of a command that rewrites the worktree or moves HEAD apart from the
    index. branch_of(i) names the branch checked out where segment i runs (for update-ref refs/heads/<current>)."""
    segs = segments(quiet_quotes(command))
    index_set = False
    tree_made = False
    for i, seg in enumerate(segs):
        if INDEX_ENV_RX.search(seg) and not GIT_SEG_RX.match(seg):
            index_set = True   # PowerShell: $env:GIT_INDEX_FILE='...'; git read-tree ...
        m = GIT_SEG_RX.match(seg)
        if not m:
            continue
        sub, rest = m.group(2).lower(), m.group(3)
        args = re.findall(r"\"[^\"]*\"|'[^']*'|\S+", rest)
        words = [x.strip("\"'") for x in args]
        pos = [w for w in words if not w.startswith("-")]
        if sub == "stash":
            if not pos or pos[0].lower() not in ("list", "show"):
                yield i, "git stash (rewrites the worktree and index)"
        elif sub == "reset":
            if any(w in ("--hard", "--merge", "--keep") for w in words):
                yield i, "git reset " + next(w for w in words if w in ("--hard", "--merge", "--keep"))
        elif sub == "read-tree":
            own_index = index_set or bool(INDEX_ENV_RX.search(seg[:m.start(2)]))
            if not own_index or any(w == "-u" or (w.startswith("-") and not w.startswith("--") and "u" in w) for w in words):
                yield i, "git read-tree on the shared index"
        elif sub == "checkout-index":
            yield i, "git checkout-index (writes the worktree)"
        elif sub == "symbolic-ref":
            if (pos and pos[0].upper() == "HEAD") and (len(pos) > 1 or any(w in ("-d", "--delete") for w in words)):
                yield i, "git symbolic-ref HEAD (moves HEAD)"
        elif sub == "commit-tree":
            tree_made = True
        elif sub == "update-ref":
            ref = pos[0] if pos else ""
            if ref.upper() == "HEAD" or (ref.startswith("refs/heads/") and ref == "refs/heads/" + (branch_of(i) or "")):
                yield i, f"git update-ref {ref} (moves HEAD without the index)"
            if tree_made and ref.startswith("refs/heads/"):
                yield i, f"git commit-tree then update-ref {ref}"

def live_in_checkout(root, me, my_ticket, actors):
    """Other agents live in this checkout: their uncommitted touches (same liveness as foreign_live) or a shell call of theirs
    running in it now."""
    out, t = [], now()
    for evs in touches(root).values():
        for e in evs:
            k = actor_key(e.get("s"), e.get("a"))
            if k == me or any(x[0] == k for x in out):
                continue
            a = actors.get(k)
            tid = e.get("t") or (a or {}).get("ticket")
            if tid and tid == my_ticket:
                continue
            if (tid and ticket_live(tid, actors)) or (not tid and actor_live(a, t)):
                out.append((k, a or {"sid": e.get("s"), "agent": e.get("a")}, tid))
    try:
        key = str(root).lower()
        for f in STATE_DIR.glob("bash-*.json"):
            o = read_json(f)
            k = actor_key((o or {}).get("sid"), (o or {}).get("agent"))
            if o and k != me and t - float(o.get("start") or 0) <= 1800 and not any(x[0] == k for x in out) \
                    and any(str(Path(r)).lower() == key for r in (o.get("repos") or [])):
                out.append((k, actors.get(k) or {"sid": o.get("sid"), "agent": o.get("agent")}, None))
    except Exception:
        pass
    return out

def rewrite_guard(command, repos, me, my_ticket, actors, cwd=None):
    if rewrite_ok(command) or not repos:
        return None
    try:
        at = segment_roots(command, cwd)
        def targets(i):
            t = at[i] if i < len(at) else None
            return repos if t is None else [t] if t else []   # can't tell which: check every repo the command names
        for root, what in [(t, w) for i, w in rewrite_reasons(command, lambda i: current_branch((targets(i) or repos)[0]))
                           for t in targets(i)]:
            others = live_in_checkout(root, me, my_ticket, actors)
            if others:
                _, a, tid = others[0]
                return (f"COMMIT GATE (M.ORCH-T2875): refused {what} in {Path(root).name}: {len(others)} other live agent(s) "
                        f"work in this checkout, e.g. {describe(a)}" + (f" on {tid}" if tid else "") + ". Rewriting the "
                        "worktree or moving HEAD apart from the index there reverts or strands their uncommitted work. "
                        "Commit your own paths (git commit -m \"... (<ID>)\" -- <paths>) and leave the rest alone. If the "
                        "user told you to do this anyway, rerun with MINDATTIC_REWRITE_OK=1 in front of the command.")
    except Exception:
        return None
    return None

def head_moved_paths(root, me, actors, log):
    """Paths the real index (.git/index) differs from HEAD on that no live agent touched, and those of them whose staged
    content is an older commit's: the sign HEAD was moved without the index, so committing them would revert landed work."""
    env = {k: v for k, v in os.environ.items() if k != "GIT_INDEX_FILE"}
    staged = zlist(git(root, "diff", "--cached", "--name-only", "-z", "HEAD", env=env))
    globs, ok = shared_globs(root), override_paths()
    untouched = []
    for p in sorted(staged):
        if is_shared(p, globs, ok):
            continue
        if any(actor_key(e.get("s"), e.get("a")) == me or actor_live(actors.get(actor_key(e.get("s"), e.get("a"))))
               or (e.get("t") and ticket_live(e.get("t"), actors)) for e in log.get(p, [])):
            continue
        untouched.append(p)
    if not untouched:
        return [], []
    untouched = untouched[:200]
    blobs = {}
    for line in git(root, "ls-files", "-s", "-z", "--", *untouched, env=env).split("\0"):
        m = re.match(r"\d+ ([0-9a-f]+) \d\t(.*)$", line, re.S)
        if m:
            blobs[m.group(2)] = m.group(1)
    older = set()
    for c in git(root, "rev-list", "--max-count=20", "HEAD~1").split():
        for line in zlist(git(root, "ls-tree", "-r", "-z", c, "--", *untouched)):
            m = re.match(r"\d+ blob ([0-9a-f]+)\t(.*)$", line, re.S)
            if m and blobs.get(m.group(2)) == m.group(1):
                older.add(m.group(2))
        if len(older) == len(untouched):
            break
    return untouched, sorted(older)

def handle(data, provider="claude", event_arg=None):
    if (os.environ.get("MINDATTIC_COMMIT_GATE") or "").lower() in ("off", "0", "false", "no"):
        return None
    event = data.get("hook_event_name") or data.get("hookEventName") or event_arg or ""
    sid = first_str(data.get("session_id"), data.get("sessionId"), data.get("conversationId"))
    agent = first_str(data.get("agent_id"), data.get("agentId"))
    if not sid:
        return None
    if event == "SubagentStart":
        a = load_actor(sid, agent)
        sp = STATE_DIR / f"spawn-{safe(sid)}.json"
        with locked(sp):
            pend = read_json(sp, []) or []
            pend = [p for p in pend if now() - float(p.get("at") or 0) <= 300]
            if pend:
                kind = str(data.get("agent_type") or data.get("agentType") or "").strip().lower()
                i = next((i for i, p in enumerate(pend) if kind and p.get("kind") == kind), 0)
                learn_ticket(a, pend.pop(i).get("ticket"), LIKELY)
                write_json(sp, pend)
        save_actor(a)
        return None
    if event in ("SubagentStop", "SessionEnd"):
        if event == "SessionEnd":
            for f in STATE_DIR.glob(f"actor-{safe(sid)}--*.json"):
                x = read_json(f)
                if isinstance(x, dict):
                    x["ended"], x["ticket"], x["strength"] = now(), None, 0
                    write_json(f, x)
            drop_marks(sid)
        else:
            a = load_actor(sid, agent)
            a["ended"], a["ticket"], a["strength"] = now(), None, 0
            write_json(actor_path(sid, agent), a)
            if agent:
                drop_marks(sid, agent)
        sweep()
        return None
    tool = data.get("tool_name") or ""
    tin = data.get("tool_input") if isinstance(data.get("tool_input"), dict) else {}
    if not tool and isinstance(data.get("toolCall"), dict):
        tool, tin = agy_call(data["toolCall"])
    cwd = first_str(tin.get("Cwd"), data.get("cwd"), data.get("workspaceRoot"), os.getcwd())
    a = load_actor(sid, agent)
    me = actor_key(sid, agent)

    if event == "PostToolUse":
        if tool in ("Bash", "PowerShell", "shell", "run_shell_command"):
            attribute_shell(data, sid, agent, a, all_actors())
        elif tool in EDIT_TOOLS:
            # Recorded only once the edit has run: an edit a later hook or a permission prompt denied never reaches
            # PostToolUse, so it can't leave a phantom touch that blocks another agent's commit of the same path.
            root, rel = edit_target(tin)
            if root and rel:
                record_touch(root, rel, sid, agent, a)
        return None
    if event != "PreToolUse":
        return None

    out = None
    if tool in ("Agent", "Task"):
        text = " ".join(str(tin.get(k) or "") for k in ("description", "prompt"))
        ids = list(dict.fromkeys(m.group(1) for m in ID_RX.finditer(text)))
        kind = str(tin.get("subagent_type") or "").strip().lower()
        if ids and kind not in READ_ONLY_AGENTS and (os.environ.get("MINDATTIC_ALLOW_CONTAINER_SPAWN") or "") != "1":
            # Nothing above a task is handed to a subagent (MINDATTIC_AGENT.md, MAT-T581): refuse when every open
            # ticket the brief names is a container. A brief naming a leaf task (plus its parents for context) passes.
            why = {t: ticket_container(t) for t in ids}
            if all(why.values()):
                listed = "; ".join(f"{t} is {w}" for t, w in why.items())
                save_actor(a)
                return deny(provider, event,
                            f"Subagent refused: {listed}. Only leaf level:task tickets are handed to a subagent "
                            "(vision from above, build from below). Split it first (planner agent, or "
                            "`tickets ticket split <ID> --task \"...\"` / `tickets ticket new --parent <ID> --level task`) "
                            "and hand the subagent one task ID. Read-only roles (Explore, planner, reviewer, researcher) "
                            "may take a container.")
        p = STATE_DIR / f"spawn-{safe(sid)}.json"
        with locked(p):   # one without a ticket is queued too, or the next subagent to start would get its neighbour's
            pend = [x for x in (read_json(p, []) or []) if now() - float(x.get("at") or 0) <= 300]
            pend.append({"ticket": ids[0] if ids else None, "kind": kind or "general-purpose", "at": now()})
            write_json(p, pend)
        save_actor(a)
        return None

    if tool in EDIT_TOOLS:
        root, rel = edit_target(tin)
        save_actor(a)
        if root and rel:
            actors = all_actors()
            others = foreign_live(root, rel, me, a.get("ticket"), actors)
            if others and is_clean(root, rel):   # that agent undid its change: nothing of it is left to protect
                append_events(root, [{"k": "clear", "p": rel, "s": sid, "a": agent, "at": now()}])
                others = []
            if provider == "agy":
                record_touch(root, rel, sid, agent, a)   # agy wires PreToolUse only: no later event to record it on
            if others:
                o, tid = others[0]
                out = note(provider, event,
                           f"COMMIT GATE (M.ORCH-T1530): {rel} already has uncommitted changes "
                           + (f"for {tid} " if tid else "") + f"from {describe(o)}. Another agent is mid-work in this "
                           "file: don't commit its changes with your ticket, and don't stage, unstage, revert or reformat "
                           "them. If your ticket truly needs this file, keep your edit minimal and commit only your own "
                           "hunks; the commit gate refuses a commit carrying another live ticket's work.")
        return out

    command = command_of(tin)
    if not command:
        save_actor(a)
        return None
    actors = all_actors()
    reason = close_guard(command, sid, agent, a, actors)
    if reason:
        save_actor(a)
        return deny(provider, event, reason)
    bare = bare_text(command)
    for m in SURE_RX.finditer(bare):
        learn_ticket(a, m.group(1).upper(), SURE)
    for m in GUESS_RX.finditer(bare):
        learn_ticket(a, m.group(1).upper(), GUESS)
    for m in CLAIM_CMD_RX.finditer(bare):
        drop_own_claims(sid, m.group(1).upper() if m.group(1) else None)   # a fresh claim: its generation is learned anew
    repos = repos_named(command, cwd)
    reason = push_guard(command, repos) or rewrite_guard(command, repos, me, a.get("ticket"), actors, cwd)
    if reason:
        save_actor(a)
        return deny(provider, event, reason)
    if GIT_COMMIT_RX.search(bare):
        tid = commit_subject_id(command)
        learn_ticket(a, tid, SURE)
        p = STATE_DIR / f"commit-{safe(sid)}.json"
        with locked(p):
            marks = [x for x in (read_json(p, []) or []) if now() - float(x.get("at") or 0) <= MARKER_SECS]
            marks.append({"agent": agent, "ticket": tid, "repos": [str(r) for r in repos], "at": now()})
            write_json(p, marks[-20:])
    save_actor(a)
    mark = bash_mark(data)
    if mark and repos and provider != "agy":   # agy has no PostToolUse to remove it
        write_json(mark, {"sid": sid, "agent": agent, "start": now(), "command": command[:4000],
                          "repos": [str(r) for r in repos]})
    return None

# ---- git hook ------------------------------------------------------------------------------------------------------

def commit_msg(msgfile):
    if (os.environ.get("MINDATTIC_COMMIT_GATE") or "").lower() in ("off", "0", "false", "no"):
        return 0
    try:
        lines = [l.rstrip("\r\n") for l in Path(msgfile).read_text(encoding="utf-8", errors="replace").splitlines()]
    except Exception:
        return 0
    subject = next((l for l in lines if l.strip() and not l.startswith("#")), "")
    if re.match(r"(?:Merge |fixup! |squash! |amend! )", subject):
        return 0
    m = re.search(r"\((" + ID + r")\)\"?\s*$", subject)
    ticket = m.group(1).upper() if m else None
    root = Path(git(os.getcwd(), "rev-parse", "--show-toplevel").strip())
    try:
        committed = zlist(git(root, "diff", "--cached", "--name-only", "-z", "HEAD"))
    except subprocess.TimeoutExpired:
        sys.stderr.write(f"COMMIT GATE (MAT-T804) warning: git took over {GIT_SECS} s to list this commit's files, so other "
                         "agents' work was not checked. Look over what it took: git show --stat\n")
        return 0
    except Exception:
        return 0   # first commit, or no HEAD: nothing to protect yet
    idx = os.environ.get("GIT_INDEX_FILE") or ".git/index"
    bare = Path(idx).name in ("index", "index.lock")
    sid = first_str(os.environ.get("CLAUDE_CODE_SESSION_ID"), os.environ.get("CODEX_SESSION_ID"))
    agent = None
    if sid:
        marks = [x for x in (read_json(STATE_DIR / f"commit-{safe(sid)}.json", []) or [])
                 if now() - float(x.get("at") or 0) <= MARKER_SECS and (not ticket or x.get("ticket") in (ticket, None))
                 and (not x.get("repos") or any(str(root).lower() == str(Path(r)).lower() for r in x["repos"]))]
        if marks:
            agent = marks[-1].get("agent")
    me = actor_key(sid, agent) if sid else None
    actors = all_actors()
    globs, ok = shared_globs(root), override_paths()
    log = touches(root)

    refuse, soft = [], []   # (path, actor, ticket)
    for path in committed:
        if is_shared(path, globs, ok):
            continue
        for e in log.get(path, []):
            k = actor_key(e.get("s"), e.get("a"))
            if me and k == me:
                continue
            a = actors.get(k) or {"sid": e.get("s"), "agent": e.get("a")}
            tid = e.get("t") or a.get("ticket")
            if tid and ticket and tid == ticket:
                continue
            if tid and ticket_live(tid, actors):
                # Same session, subagent unknown: it may be this agent's own earlier work under another ticket.
                if not me or e.get("s") != sid or agent:
                    refuse.append((path, a, tid))
                else:
                    soft.append((path, a, tid))
            elif not tid and actor_live(actors.get(k)) and e.get("s") != sid:
                soft.append((path, a, None))
    if bare:
        refuse += [x for x in soft if x[1].get("sid") != sid]
        soft = [x for x in soft if x[1].get("sid") == sid]

    def lines_of(items):
        seen, out = set(), []
        for path, a, tid in items:
            if path in seen:
                continue
            seen.add(path)
            out.append(f"  {path}  <- " + (f"{tid}, " if tid else "") + describe(a))
        return out[:12] + ([f"  ... and {len(seen) - 12} more"] if len(seen) > 12 else [])

    if refuse:
        tids = sorted({t for _, _, t in refuse if t})
        msg = ["", "COMMIT GATE (M.ORCH-T1530): commit refused. It would take uncommitted work another live agent made"
               + (f" for {', '.join(tids)}" if tids else "") + (f", not for {ticket}" if ticket else "") + ":"]
        msg += lines_of(refuse)
        if bare:
            msg += ["This is a bare commit of the whole index (or -a). In a shared checkout commit by path:",
                    "  git commit -m \"<subject> (<ID>)\" -- <your paths>"]
        msg += ["Leave those files alone (don't stage, unstage, revert or stash them); their agent commits them.",
                "If a file is genuinely shared and both tickets need it, rerun with MINDATTIC_SHARED_OK=<path>[,<path>]",
                "(Bash: MINDATTIC_SHARED_OK=docs/x.json git commit ...; PowerShell: $env:MINDATTIC_SHARED_OK='docs/x.json'; git commit ...).", ""]
        sys.stderr.write("\n".join(msg) + "\n")
        return REFUSE_EXIT

    moved_warn = []
    if not rewrite_ok() and not re.match(r"Revert ", subject):
        try:
            untouched, older = head_moved_paths(root, me, actors, log)
            crowded = bool(untouched) and bool(live_in_checkout(root, me, ticket, actors))
            if older and crowded:
                msg = ["", "COMMIT GATE (M.ORCH-T2875): commit refused. The index (.git/index) holds older committed versions of",
                       "files no live agent touched, the sign HEAD was moved without the index (update-ref, commit-tree, a",
                       "symbolic-ref switch). Other agents work in this checkout; this would revert landed work:"]
                msg += [f"  {p}" for p in older[:12]] + ([f"  ... and {len(older) - 12} more"] if len(older) > 12 else [])
                msg += ["Bring the index back to HEAD for just those paths (git restore --staged -- <path>) and commit your",
                        "own paths. If the user told you to commit this anyway, rerun with MINDATTIC_REWRITE_OK=1.", ""]
                sys.stderr.write("\n".join(msg) + "\n")
                return REFUSE_EXIT
            if older or crowded:
                shown = older or untouched
                moved_warn = ["COMMIT GATE (M.ORCH-T2875) warning: the index differs from HEAD on files no live agent touched"
                              + (" (staged as an older commit's version: was HEAD moved without the index?)" if older else "")
                              + ":"] + [f"  {p}" for p in shown[:12]] + ([f"  ... and {len(shown) - 12} more"] if len(shown) > 12 else [])
        except Exception:
            pass

    if ticket and ticket_open(ticket) and not mesh_override():
        refusal, held, stamp = mesh_fence(ticket, sid, "commit", by_session=False)
        if held:
            refusal = (f"COMMIT GATE (M.ORCH-T2632): commit refused. {held}. Its holder carries the ticket now; this work "
                       "would land beside theirs. Drop it, or hand it to the holder. " + OVERRIDE_HOW)
        if refusal:
            sys.stderr.write("\n" + refusal + "\n\n")
            return REFUSE_EXIT
        if stamp:
            try:
                subprocess.run(["git", "-C", str(root), "interpret-trailers", "--in-place", "--if-exists", "replace",
                                "--trailer", f"{MESH_TRAILER}: {ticket} gen {gen_text(*stamp)}", str(Path(msgfile).resolve())],
                               capture_output=True, timeout=5)
            except Exception:
                pass

    warn = moved_warn
    if soft:
        warn += ["COMMIT GATE (M.ORCH-T1530) warning: these files also have changes from another agent whose ticket is unknown:"]
        warn += lines_of(soft)
    if bare:
        others = {actor_key(e.get("s"), e.get("a")) for evs in log.values() for e in evs}
        others = [k for k in others if k != me and actor_live(actors.get(k))]
        if others:
            warn += [f"COMMIT GATE (M.ORCH-T1530) warning: bare commit in a checkout {len(others)} other live agent(s) work in.",
                     "Commit by path next time: git commit -m \"<subject> (<ID>)\" -- <paths>"]
    try:
        unstaged = set(zlist(git(root, "diff", "--name-only", "-z")))
    except Exception:
        unstaged = set()
    partial = []
    for path in committed:
        if path in unstaged:
            for e in log.get(path, []):
                if actor_key(e.get("s"), e.get("a")) != me:
                    partial.append((path, actors.get(actor_key(e.get("s"), e.get("a"))) or {"sid": e.get("s"), "agent": e.get("a")},
                                    e.get("t")))
    if partial:
        warn += ["COMMIT GATE (M.ORCH-T1530) WARNING: staged files that still have unstaged hunks another agent touched.",
                 "Check the staged hunks are only yours and that they compile on their own (a mis-splice breaks main):"]
        warn += lines_of(partial)
    if warn:
        sys.stderr.write("\n".join(warn) + "\n")

    try:
        t = now()
        append_events(root, [{"k": "clear", "p": p, "s": sid, "a": agent, "t": ticket, "at": t,
                               **({"own": 1} if p in unstaged else {})} for p in committed])
    except Exception:
        pass
    return 0

def main():
    if len(sys.argv) > 2 and sys.argv[1] == "git-commit-msg":
        try:
            return commit_msg(sys.argv[2])
        except Exception as e:
            sys.stderr.write(f"COMMIT GATE (MAT-T804) warning: the shared-checkout check didn't run ({type(e).__name__}); "
                             "committing anyway.\n")
            return 0   # fail open
    try:
        raw = sys.stdin.buffer.read().decode("utf-8", errors="replace")
        data = json.loads(raw) if raw.strip() else {}
        provider = (sys.argv[1] if len(sys.argv) > 1 else "claude").lower()
        event_arg = sys.argv[2] if len(sys.argv) > 2 else None
        out = handle(data, provider, event_arg) if isinstance(data, dict) else None
    except Exception:
        return 0   # fail open
    if out:
        try:
            sys.stdout.write(json.dumps(out))
            sys.stdout.flush()
        except Exception:
            pass
    return 0

if __name__ == "__main__":
    sys.exit(main())
