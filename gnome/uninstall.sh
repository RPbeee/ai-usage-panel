#!/usr/bin/env bash
# AI Usage panel widget — uninstaller (Ubuntu / GNOME)
set -uo pipefail
UUID="ai-usage@yazawa.local"
gnome-extensions disable "$UUID" 2>/dev/null || true
rm -rf "$HOME/.local/share/gnome-shell/extensions/$UUID"
rm -rf "$HOME/.local/share/ai-usage-panel"
rm -f "$HOME/.config/argos/ai-usage.1r.5m+.py"
echo "削除しました（キャッシュ ~/.cache/ai-usage-panel は残してあります。不要なら消してください）"
