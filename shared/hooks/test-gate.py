#!/usr/bin/env python3
# MindAttic test gate (MAT-T121): GOLDEN RULE enforcement - verification is build-only; test suites and soaks run
# only when the user's own latest prompt asked for them (/test, /tests, /run tests, "run the tests").
#
# Wired by install-hooks.ps1 for every CLI (Claude, Codex, Kimi, agy) on three events:
#   UserPromptSubmit  records, per session, whether the prompt the user just typed asks for tests (each new prompt
#                     replaces the last, so permission lasts exactly one user turn).
#   SubagentStart     snapshots the parent turn's permission for that subagent (by agent_id), so a subagent started
#                     by a /test turn keeps it even after the user types something else, and one started by any
#                     other turn never gains it.
#   PreToolUse        refuses a shell call whose command runs a test runner or soak (test-gate-patterns.json, plus
#                     the repo's own .agent/test-gate-patterns.json) unless that permission is on. A subagent's tool
#                     call carries its parent's session_id, so it reads the parent's permission when it has no
#                     snapshot of its own.
#
# Fails open: any error in this script allows the call (exit 0, no output). It must never brick a CLI.
# Usage: python test-gate.py [provider [event]]   (hook JSON on stdin; provider claude|codex|kimi|agy picks the deny
# shape, agy needs the event named since its payload doesn't carry one)
import json, os, re, sys, time
from pathlib import Path

HERE = Path(__file__).resolve().parent
PATTERNS_FILE = HERE / "test-gate-patterns.json"
STATE_DIR = Path(os.environ.get("MINDATTIC_TEST_GATE_DIR") or (Path.home() / ".claude" / "session-context" / "test-gate"))
MAX_AGE = 12 * 3600          # a permission older than this is stale even if no new prompt replaced it
KEEP_FILES = 3 * 24 * 3600   # state files untouched this long are swept

REFUSAL = ("GOLDEN RULE (MAT-T121): test suites and soaks run only when the user asks. This command runs {name}, "
           "and the user's latest prompt didn't ask for tests (/test, /tests, /run tests, or \"run the tests\"). "
           "Verify by building only (dotnet build, npm run build, cargo build, tsc, ...), commit, and move on to the "
           "next piece of work; the user runs the suite once, last, with /test. Owner: \"you can't sit around idle "
           "for half an hour to run entire test suites... this needs to be a GOLDEN RULE that everything follows.\"")

# ---- what the user asked for -------------------------------------------------------------------------------------

# The negation must sit right before "run", with at most five filler words between that keep it a refusal ("don't run",
# "I do not want you to run", "I don't think you should run", "you shouldn't have run", MAT-T608, MAT-T806), so "don't
# forget to run the tests", "never mind, run the tests" and "don't commit until you run the tests" still ask: forget,
# commit and until aren't filler. "Don't you think we should run the tests" asks too.
NEGATION_FILLER = (r"(?:you|i|we|me|us|to|want|wish|need|ever|even|go|ahead|and|bother|try|actually|really|please|be|it|"
                   r"think|should|have(?=\s+to\b|\s+$))")
DONT = (r"(?:don['’]?t(?!\s+you\s+think\b)|do\s+not|never|no\s+need\s+to|must\s+not|mustn['’]?t|should\s+not|"
        r"shouldn['’]?t)")
CANT = r"(?:won['’]?t|will\s+not|can['’]?t|cannot)"
FILLERS = r"(?:" + NEGATION_FILLER + r"\s+){0,5}"
NEGATION = re.compile(r"\b(?:" + DONT + "|" + CANT + r"|skip|avoid)\s+" + FILLERS + "$", re.I)
# "don't build or run tests", "do not commit, push or run the tests", "don't build and run tests": one negation covers
# both verbs. A word that turns the sentence around ("don't forget to build and run", "never mind the docs and run",
# "don't commit until it builds and run") ends its reach, and so does a comma before "and".
TURN = (r"(?:forget|fail|neglect|hesitate|worry|mind|wait|stop|lazy|shy|afraid|until|unless|till?|before|after|without|"
        r"but|then|just|instead|yet|so|fix)")
VERB_WORD = r"(?!" + TURN + r"\b)[\w'’-]+"
NEGATED_PAIR = re.compile(r"\b(?:(?:" + DONT + "|" + CANT + r")[^\S\n]+(?:" + VERB_WORD + r"[^\S\n]*,?[^\S\n]+){1,6}?n?or|"
                          + DONT + r"[^\S\n]+(?:" + VERB_WORD + r"[^\S\n]+){1,6}?and)[^\S\n]+" + FILLERS + "$", re.I)
# "commit without having to run tests" refuses; "don't commit without having run the tests" is a double negative that asks.
WITHOUT = re.compile(r"\bwithout\s+(?:(?:you|us|me|having|needing|to|have|ever|even|first)\s+){0,4}$", re.I)
NOT_WORD = re.compile(r"\b(?:" + DONT + "|" + CANT + r")\b[^.;!?\n]*$", re.I)
# "why did you run the tests?" asks about a run that already happened.
PAST_RUN = re.compile(r"\bdid\s+(?:you|we|i|it|he|she|they|(?:the|that|this)\s+\w+)\s+"
                      r"(?:(?:even|ever|actually|really|just|last|already|also|have\s+to|need\s+to)\s+){0,3}$", re.I)

def negated(before):
    """Whether the text before a "run (the) tests" turns it into something other than a request."""
    if NEGATION.search(before) or NEGATED_PAIR.search(before) or PAST_RUN.search(before):
        return True
    m = WITHOUT.search(before)
    return bool(m and not NOT_WORD.search(before[:m.start()]))

ASK_PHRASES = [
    # "run tests", "run the tests", "run all the tests", "run the unit tests", "run the full test suite", "rerun tests"
    re.compile(r"\b(?:re-?)?run\s+(?:the\s+|all\s+(?:of\s+)?(?:the\s+)?|my\s+|our\s+)?(?:full\s+|whole\s+|entire\s+|unit\s+|core\s+)*"
               r"(?:tests?|test\s+suites?|suites?)\b", re.I),
    # "run the soak", "run a balance soak", "run the balance sim"
    re.compile(r"\b(?:re-?)?run\s+(?:the\s+|a\s+|an\s+)?(?:\w+\s+)?(?:soaks?|balance\s+(?:runs?|sims?|simulations?|soaks?|reports?))\b", re.I),
]

def asks_for_tests(prompt):
    """Whether a typed prompt explicitly asks for tests: a /test or /tests (or /run tests) command, or a plain
    "run (the) tests" request that isn't negated ("don't run the tests"). Quoted and backticked text is ignored, so a
    prompt quoting the rule ("`/run tests` runs the suite") doesn't grant it."""
    text = str(prompt or "")
    head = text.lstrip()
    # The command itself, typed or as Claude Code expands it.
    if re.match(r"/(?:run\s+)?tests?(?:\s|$)", head, re.I):
        return True
    if re.search(r"<command-name>\s*/?(?:tests?)\s*</command-name>", text, re.I):
        return True
    if re.search(r"<command-name>\s*/?run\s*</command-name>.*?<command-args>\s*tests?\s*</command-args>", text, re.I | re.S):
        return True
    # A spoken request, outside quotes and code.
    plain = re.sub(r"```.*?```|`[^`\n]*`|\"[^\"\n]*\"|“[^”\n]*”|<[^>\n]+>", " ", text, flags=re.S)
    for rx in ASK_PHRASES:
        for m in rx.finditer(plain):
            if not negated(plain[max(0, m.start() - 120):m.start()]):
                return True
    return False

# ---- what a command runs -------------------------------------------------------------------------------------------

def load_patterns(cwd):
    out = []
    files = [PATTERNS_FILE]
    root = repo_root(cwd)
    if root:
        files.append(root / ".agent" / "test-gate-patterns.json")
    for f in files:
        try:
            data = json.loads(f.read_text(encoding="utf-8"))
        except Exception:
            continue
        for p in data.get("patterns") or []:
            try:
                out.append((p.get("name") or p["regex"], re.compile(p["regex"], re.I), p.get("at", "command")))
            except Exception:
                continue  # one bad pattern never disables the rest
    return out

def repo_root(cwd):
    try:
        p = Path(cwd).resolve() if cwd else None
        while p and p != p.parent:
            if (p / ".git").exists():
                return p
            p = p.parent
    except Exception:
        pass
    return None

WRAPPERS = [
    r"[\"'`(){}]+",                                         # quotes, subshells, script blocks
    r"&\s*",                                                # PowerShell call operator
    r"\.\s+(?=\S)",                                         # dot-sourcing
    r"(?:call|time|exec|nohup|start(?:\s+/\w+)*)\s+",
    r"env(?:\s+-\S+)*\s+",
    r"timeout(?:\s+-[sk]\s+\S+|\s+-\S+)*\s+\d[\w.]*\s+",           # timeout [-s SIG] [-k T] DURATION cmd
    r"nice(?:\s+-n\s*\S+|\s+-\S+)*\s+",
    r"stdbuf(?:\s+-\S+)*\s+",
    r"xvfb-run(?:\s+-[efnpsw]\s+(?:\"[^\"]*\"|'[^']*'|\S+)|\s+-\S+)*\s+",
    r"[A-Za-z_][A-Za-z0-9_]*=(?:\"[^\"]*\"|'[^']*'|\S*)\s+",  # VAR=x cmd
    r"if\b\s*(?:!\s*)?|(?:elif|elseif|while|until)\b\s*(?:!\s*)?",  # the condition of an if or a loop runs too
    r"param\s*\([^()]*\)\s*",
    r"\[[\w.\[\]]+\]\s*(?=[(@$&])",                             # PowerShell cast: [void](...), [string[]]$x = ...
    r"@(?=\()",                                              # PowerShell @( ... )
    # $out = cmd, $x, $y = cmd, $r.Out += cmd; a quoted value is a string, not a command.
    r"\$(?!env:)\w[\w:.]*(?:\s*,\s*\$\w[\w:.]*)*\s*\+?=(?!=)\s*(?![\s(@]*[\"'])",
    r"\$env:[A-Za-z_][A-Za-z0-9_]*\s*=\s*(?:\"[^\"]*\"|'[^']*'|\S*)\s*",
    r"cmd(?:\.exe)?\s+/[ckCK]\s+",
    r"(?:powershell|pwsh)(?:\.exe)?(?:\s+-(?:NoProfile|nop|NoLogo|NonInteractive|noni|NoExit|Sta|Mta)\b"
    r"|\s+-(?:ExecutionPolicy|ep|ex|WindowStyle|w|WorkingDirectory|wd|OutputFormat|of|InputFormat|if|Version|v)\s+\S+)*"
    r"(?:\s+-(?:c|command|file|f)\b)?\s+(?=[^\s-])",
    r"(?:python[\d.]*|py|node|ruby|perl)(?:\.exe)?(?:\s+-[XW]\s*\S+|\s+-(?![mXW]\b)[A-Za-z]+\b)*\s+(?=[^\s-])",  # interpreter running a script
    r"(?:ba|z|da)?sh(?:\.exe)?(?:\s+-\w*c\w*|\s+-[a-z]+)*\s+(?=[\"'])",
    r"(?:ba|z|da)?sh(?:\.exe)?\s+(?=\S+\.sh\b)",
    r"(?:npx|pnpx|bunx)(?:\.cmd)?(?:\s+-\S+)*\s+",
    r"(?:yarn\s+dlx|pnpm\s+(?:exec|dlx)|npm\s+exec(?:\s+--)?|uv\s+run|poetry\s+run|pipenv\s+run|hatch\s+run|dotnet\s+tool\s+run)\s+",
]
WRAPPER_RX = re.compile(r"\s*(?:" + "|".join(WRAPPERS) + r")", re.I)

def strip_bodies(command):
    # Heredoc and here-string bodies are data (a file's text, a commit message), not commands.
    c = re.sub(r"<<-?\s*([\"']?)(\w+)\1[^\n]*\n.*?\n\s*\2\s*(?=\n|$)", "\n", command, flags=re.S)
    return re.sub(r"@([\"'])\s*\n.*?\n\1@", "\n", c, flags=re.S)

# A shell wrapper's quoted script is commands, not data: `cmd /c "cd x & dotnet test"`, `bash -lc 'dotnet test'`,
# `pwsh -Command "..."`. unwrap_shells() lifts that body out onto its own lines before quoted text is masked.
SHELL_BODY_RX = re.compile(
    r"(?<![\w.-])(?:cmd(?:\.exe)?\s+/[ckCK]"
    r"|(?:ba|z|da)?sh(?:\.exe)?(?:\s+-\w+)*?\s+-\w*c\w*"
    r"|(?:powershell|pwsh)(?:\.exe)?(?:\s+-\S+(?:\s+(?!-)[^\s\"']+)?)*?\s+-(?:c|command))"
    r"\s+(?:\"((?:[^\"\\]|\\.)*)\"|'([^']*)')", re.I)
# Quoted strings (an opening quote never follows a word character, so "don't" opens nothing; an unclosed one is literal).
QUOTED_RX = re.compile(r"(?<!\w)\"[^\"]*\"|(?<!\w)'[^']*'(?!\w)")
SEP_RX = re.compile(r"[;\n|]|&&|(?<![<>&])&(?![>&])|\$\(|\b(?:then|do|else)\b")

# What stands before a script block that has no space inside it, "%{pytest}" or "try{pytest}"; anything else like that is
# a brace expansion or a literal.
BLOCK_HEAD_RX = re.compile(r"(?:^|[)%&|;(\n]|(?<![\w$.-])(?:try|else|finally|do|begin|process|end|catch|default|foreach|"
                           r"foreach-object|where-object|measure-command|invoke-command|function\s+[\w:-]+)|"
                           r"\s-scriptblock)\s*$", re.I)

def block_braces(masked):
    """Positions of the braces around a script block or command group ("if ($x) { dotnet test }"). Left out: ${var},
    @{ hashtable }, {{ template }}, brace expansion ({a,b}, {1..3}), {} and unpaired braces."""
    out, stack = set(), []
    for i, c in enumerate(masked):
        if c == "{":
            stack.append(i)
        elif c == "}" and stack:
            o = stack.pop()
            if masked[o - 1:o] in ("$", "@", "{") or masked[o + 1] == "{":
                continue
            body = re.sub(r"\"[^\"]*\"|'[^']*'", "", masked[o + 1:i])
            if re.search(r"\s", body) or (body and not re.search(r",|\.\.", body) and BLOCK_HEAD_RX.search(masked[max(0, o - 80):o])):
                out.update((o, i))
    return out

def unwrap_shells(command):
    for _ in range(4):
        # A double-quoted body runs to its unescaped closing quote: `bash -c "cd \"C:\My Dir\" && dotnet test"` ended at
        # the first \" and masked the runner after it (MAT-T606). Its escaped quotes are quotes again once lifted out.
        new = SHELL_BODY_RX.sub(lambda m: "\n" + (m.group(1).replace('\\"', '"') if m.group(1) is not None else m.group(2)) + "\n",
                                command)
        if new == command:
            break
        command = new
    return command

def mask_quotes(command):
    """The command with every quoted string's contents blanked (same length, quotes kept), so a separator inside a
    commit message never splits it; a "$(...)" inside double quotes stays, since it runs."""
    def blank(m):
        s = m.group(0)
        body = s[1:-1]
        if s[0] == '"':
            body = re.sub(r"\$\([^)]*\)?|.", lambda x: x.group(0) if x.group(0).startswith("$(") else " ", body, flags=re.S)
        else:
            body = " " * len(body)
        return s[0] + body + s[-1]
    return QUOTED_RX.sub(blank, command)

def split_commands(command):
    text = unwrap_shells(strip_bodies(command))
    masked = mask_quotes(text)
    start = 0
    braces = block_braces(masked)
    after_block = False   # just past a script block's brace, where a leading quoted string is data ("switch ($k) { 'jest' { ... } }")
    for s, e in sorted([m.span() for m in SEP_RX.finditer(masked)] + [(i, i + 1) for i in braces]):
        seg = text[start:s]
        if not (after_block and seg.lstrip()[:1] in ("'", '"')):
            yield seg
        after_block = s in braces and (text[s] == "}" or bool(seg.strip()))
        start = e
    if not (after_block and text[start:].lstrip()[:1] in ("'", '"')):
        yield text[start:]

def segments(command):
    """Each command a shell call runs, wrappers stripped and the program's leading path dropped, so patterns can
    match at the start: 'cd x && "C:/Program Files/dotnet/dotnet.exe" test' yields 'cd x' and 'dotnet.exe" test'."""
    for raw in split_commands(command):
        seg = raw
        quoted = False   # did the program name start with a quote (so its path may hold spaces)?
        for _ in range(12):
            m = WRAPPER_RX.match(seg)
            if not m or m.end() == 0:
                break
            quoted = bool(re.fullmatch(r"\s*[\"'`(){}]*[\"']", seg[:m.end()]))
            seg = seg[m.end():]
        seg = seg.strip()
        if not seg:
            continue
        # Drop the program's directory: C:\x\dotnet.exe -> dotnet.exe, ./tools/test.ps1 -> test.ps1, and a quoted
        # "C:/Program Files/x/dotnet.exe" even with spaces (only when quoted: an unquoted path ends at a space).
        path_rx = (r"(?:[A-Za-z]:)?(?:[^\s\\/\"']*[\\/]|[^\\/\"'\n]*[\\/](?=[^\"'\n]*[\"']))+" if quoted
                   else r"(?:[A-Za-z]:)?(?:[^\s\\/\"']*[\\/])+")
        m = re.match(path_rx, seg)
        if m and (m.end() < len(seg)):
            seg = seg[m.end():]
        yield seg

def runs_tests(command, patterns):
    """The name of the first test/soak pattern the command runs, or None."""
    for seg in segments(str(command or "")):
        for name, rx, at in patterns:
            if (rx.search(seg) if at == "anywhere" else rx.match(seg)):
                return name
    return None

def command_of(tool_input):
    if not isinstance(tool_input, dict):
        return None
    for key in ("command", "cmd", "script"):
        v = tool_input.get(key)
        if isinstance(v, list):
            v = [str(x) for x in v]
            # ["bash", "-lc", "dotnet test"] / ["cmd", "/c", ...] / ["pwsh", "-Command", ...]: the script is the command.
            shell = re.sub(r"(?i)\.exe$", "", re.split(r"[\\/]", v[0])[-1]).lower() if v else ""
            flag = None
            for i, x in enumerate(v[1:], 1):
                if ((shell in ("bash", "sh", "zsh", "dash") and re.fullmatch(r"-\w*c\w*", x))
                        or (shell == "cmd" and re.fullmatch(r"(?i)/[ck]", x))
                        or (shell in ("powershell", "pwsh") and re.fullmatch(r"(?i)-(?:c|command)", x))):
                    flag = i
                    break
            if flag is not None and flag + 1 < len(v):
                v = v[flag + 1] if shell in ("bash", "sh", "zsh", "dash") else " ".join(v[flag + 1:])
            else:
                v = " ".join(v)
        if isinstance(v, str) and v.strip():
            return v
    return None

# ---- permission state ----------------------------------------------------------------------------------------------

def safe(name):
    return re.sub(r"[^A-Za-z0-9_.-]", "_", str(name or ""))[:120]

def state_path(kind, key):
    return STATE_DIR / f"{kind}-{safe(key)}.json"

def read_state(kind, key):
    if not key:
        return None
    try:
        return json.loads(state_path(kind, key).read_text(encoding="utf-8"))
    except Exception:
        return None

def write_state(kind, key, value):
    if not key:
        return
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    p = state_path(kind, key)
    tmp = Path(f"{p}.{os.getpid()}.tmp")
    tmp.write_text(json.dumps(value), encoding="utf-8")
    for i in range(20):   # Windows: a reader or scanner holding p for a moment makes the replace fail; retry briefly
        try:
            os.replace(tmp, p)
            return
        except PermissionError:
            if i == 19:
                tmp.unlink()
                raise
            time.sleep(0.02)

def sweep():
    try:
        cutoff = time.time() - KEEP_FILES
        for f in STATE_DIR.glob("*.json"):
            if f.stat().st_mtime < cutoff:
                f.unlink()
    except Exception:
        pass

def permitted(sid, agent_id, now=None):
    """Whether this tool call may run tests: the subagent's own snapshot of its parent turn when it has one, else
    the session's latest typed prompt (a subagent's call carries its parent's session_id)."""
    now = now or time.time()
    s = read_state("agent", agent_id) if agent_id else None
    if s is None:
        s = read_state("session", sid)
    return bool(s and s.get("allowed") and now - float(s.get("at") or 0) <= MAX_AGE)

# ---- hook entry ----------------------------------------------------------------------------------------------------
# Claude, Codex and Kimi send Claude's snake_case payload (hook_event_name, session_id, agent_id, tool_input.command)
# and read hookSpecificOutput.permissionDecision. agy sends camelCase (conversationId, toolCall.args.CommandLine),
# names no event in it (install-hooks.ps1 passes the event as argv[2]) and reads {"decision": "deny", "reason"}.

def first_str(*values):
    for v in values:
        if isinstance(v, str) and v.strip():
            return v
    return None

def handle(data, provider="claude", event_arg=None):
    """Returns the JSON to print (a deny), or None to allow / say nothing."""
    event = data.get("hook_event_name") or data.get("hookEventName") or event_arg or ""
    sid = first_str(data.get("session_id"), data.get("sessionId"), data.get("conversationId"))
    agent_id = first_str(data.get("agent_id"), data.get("agentId"))
    if event in ("UserPromptSubmit", "PreInvocation"):
        prompt = first_str(data.get("prompt"), data.get("user_prompt"), data.get("userPrompt"), data.get("userMessage"))
        if prompt is None and event == "PreInvocation":
            return None  # agy fires this per model call; only one carrying the user's prompt sets the permission
        write_state("session", sid, {"allowed": asks_for_tests(prompt or ""), "at": time.time()})
        sweep()
        return None
    if event == "SubagentStart":
        parent = read_state("session", sid) or {"allowed": False, "at": time.time()}
        write_state("agent", agent_id, {"allowed": bool(parent.get("allowed")), "at": parent.get("at") or time.time()})
        return None
    if event == "PreToolUse":
        call = data.get("toolCall") if isinstance(data.get("toolCall"), dict) else {}
        args = call.get("args") if isinstance(call.get("args"), dict) else {}
        command = command_of(data.get("tool_input")) or first_str(args.get("CommandLine"), args.get("command"), args.get("cmd"))
        if not command:
            return None
        name = runs_tests(command, load_patterns(first_str(data.get("cwd"), data.get("workspaceRoot"), os.getcwd())))
        if not name or permitted(sid, agent_id):
            return None
        reason = REFUSAL.format(name=name)
        if provider == "agy":
            return {"decision": "deny", "reason": reason}
        return {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                       "permissionDecisionReason": reason}}
    return None

def main():
    try:
        raw = sys.stdin.buffer.read().decode("utf-8", errors="replace")
        data = json.loads(raw) if raw.strip() else {}
        provider = (sys.argv[1] if len(sys.argv) > 1 else "claude").lower()
        event_arg = sys.argv[2] if len(sys.argv) > 2 else None
        out = handle(data, provider, event_arg) if isinstance(data, dict) else None
    except Exception:
        return 0  # fail open
    if out:
        try:
            sys.stdout.write(json.dumps(out))
            sys.stdout.flush()
        except Exception:
            pass
    return 0

if __name__ == "__main__":
    sys.exit(main())
