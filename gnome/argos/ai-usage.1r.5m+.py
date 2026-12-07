#!/usr/bin/env python3
"""Argos plugin: AI usage (Claude / Codex / Gemini).

Thin wrapper — all logic lives in ai_usage.py, installed by install.sh to
~/.local/share/ai-usage-panel/ai_usage.py (fallback: the copy inside the
GNOME extension folder). Argos re-runs this every 5 minutes (see filename)
and also whenever the dropdown opens (the '+' in the filename).
"""
import os
import subprocess
import sys

CANDIDATES = [
    os.path.expanduser("~/.local/share/ai-usage-panel/ai_usage.py"),
    os.path.expanduser(
        "~/.local/share/gnome-shell/extensions/ai-usage@yazawa.local/ai_usage.py"),
]

for path in CANDIDATES:
    if os.path.isfile(path):
        out = subprocess.run(
            [sys.executable, path, "--argos"],
            capture_output=True, text=True, timeout=240,
        )
        sys.stdout.write(out.stdout)
        if out.returncode != 0:
            print("AI Usage ⚠ | color=red")
            print("---")
            print((out.stderr or "collector failed")[:300])
        break
else:
    print("AI Usage ⚠ 未インストール | color=red")
    print("---")
    print("ai_usage.py が見つかりません。install.sh を実行してください。")
