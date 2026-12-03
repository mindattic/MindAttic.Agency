"""The machine's workspace root and Temp folder, chosen at setup (M.ORCH-T2620, MAT-T540).

First match wins: the user environment variable (MINDATTIC_WORKSPACE, MINDATTIC_TEMP), then
%LOCALAPPDATA%\\MindAttic\\Setup\\setup.json ({Workspace, TempFolder}), then (workspace only) walking up from
this file to the folder that holds mindattic-agent-standard\\shared, then today's default (D:\\Projects\\MindAttic, R:\\).
"""
import json, os
from pathlib import Path

DEFAULT_WORKSPACE = r"D:\Projects\MindAttic"
DEFAULT_TEMP = "R:\\"


def _path(v):
    v = v.strip()
    return Path(v + "\\" if len(v) == 2 and v[1] == ":" else v)


def _setup_value(name):
    try:
        with open(Path(os.environ["LOCALAPPDATA"]) / "MindAttic" / "Setup" / "setup.json", encoding="utf-8-sig") as f:
            v = json.load(f).get(name)
        return v if isinstance(v, str) and v.strip() else None
    except Exception:
        return None


def workspace_root():
    v = os.environ.get("MINDATTIC_WORKSPACE") or _setup_value("Workspace")
    if v:
        return _path(v)
    for d in Path(__file__).resolve().parents:
        if (d / "mindattic-agent-standard" / "shared").is_dir():
            return d
    return Path(DEFAULT_WORKSPACE)


def temp_root():
    v = os.environ.get("MINDATTIC_TEMP") or _setup_value("TempFolder")
    return _path(v) if v else Path(DEFAULT_TEMP)


def apps_root():
    """Where deployed apps live: <Temp folder>\\MindAttic\\Apps (R:\\MindAttic\\Apps today)."""
    return temp_root() / "MindAttic" / "Apps"
