#!/usr/bin/env python3
"""
Rate limit status banner — reads from ~/.claude/rl-status.json
Shows cached status at session startup. Updated by the rate-limit-monitor skill.
"""
import json
import os
import sys
from pathlib import Path
from datetime import datetime

# rl-status.json is per login: it lives in that login's Claude home ($CLAUDE_CONFIG_DIR, else ~/.claude).
STATUS_FILE = Path(os.environ.get("CLAUDE_CONFIG_DIR") or (Path.home() / ".claude")).expanduser() / "rl-status.json"

def color(text, code):
    return f"\033[{code}m{text}\033[0m"

def number(value):
    try:
        return float(value) if value is not None else None
    except (TypeError, ValueError):
        return None

def banner(pct, text, limit):
    if pct >= limit:
        c = "31"  # red
        icon = "[!!]"
    elif pct >= 90:
        c = "91"  # bright red
        icon = "[!!]"
    elif pct >= 80:
        c = "33"  # yellow
        icon = "[ !]"
    else:
        c = "32"  # green
        icon = "[ .]"

    bar_filled = min(int(pct / 5), 20)
    bar = "█" * bar_filled + "░" * (20 - bar_filled)

    print("")
    print(color(f"  {icon} RATE LIMIT  {bar}  {text}", c))
    print("")

    if pct >= limit:
        print(color("  *** AT LIMIT — do not run tasks until reset ***", "31"))
        print("")

def main():
    # Hook stdout is a pipe, which Windows Python encodes as cp1252; the bar characters need UTF-8.
    try:
        sys.stdout.reconfigure(encoding="utf-8")
    except Exception:
        pass

    if not STATUS_FILE.exists():
        print(color("  [RATE LIMIT] No status cached yet. Will track after first session.", "33"))
        return

    try:
        with open(STATUS_FILE) as f:
            s = json.load(f)
    except Exception:
        print(color("  [RATE LIMIT] Could not read status cache.", "33"))
        return

    cached_at = s.get("timestamp", "")

    # Calculate age
    age_str = ""
    mins = None
    if cached_at:
        try:
            age = datetime.utcnow() - datetime.fromisoformat(cached_at.replace("Z",""))
            mins = int(age.total_seconds() / 60)
            age_str = f"  cached {mins}m ago"
        except Exception:
            pass

    # A login with no 5-hour window (MindAttic.Orchestrator writes no_five_hour_window and leaves out percent_used,
    # M.ORCH-T4556) has only the week to show; its reset_time is then the week's.
    if s.get("no_five_hour_window") or s.get("percent_used") is None:
        weekly = number(s.get("weekly_percent"))
        if weekly is not None:
            stop = number(s.get("weekly_stop_percent")) or 96
            reset = f"Reset: {s['reset_time']}  |  " if s.get("no_five_hour_window") and s.get("reset_time") else ""
            banner(weekly, f"WEEK  {weekly:g}% used  |  {reset}no 5-hour window{age_str}", stop)
    else:
        pct = number(s.get("percent_used")) or 0.0
        reset = s.get("reset_time", "unknown")
        tokens_left = s.get("tokens_remaining", "?")
        pct_text = s.get("percent_text") or f"{pct:.1f}%"
        banner(pct, f"{pct_text} used  |  Reset: {reset}  |  ~{tokens_left} tokens left{age_str}",
               number(s.get("five_hour_stop_percent")) or 98)

    # MindAttic.Orchestrator's pacer: set while usage is outrunning what fits before the reset.
    # It refreshes every minute while running; an older note is stale advice, so skip it.
    note = s.get("pace_note")
    if note and s.get("pace", "open") != "open" and mins is not None and mins <= 10:
        print(color(f"  [PACE: {s['pace'].upper()}] {note}", "33"))
        print("")

if __name__ == "__main__":
    main()
