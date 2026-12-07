#!/usr/bin/env bash
# AI Usage menu bar app — uninstaller (macOS)
set -uo pipefail

APP_DIR="$HOME/Applications/AI Usage.app"
APP_BIN="$APP_DIR/Contents/MacOS/AIUsage"
PLIST_LABEL="local.yazawa.ai-usage"
LAUNCH_AGENT="$HOME/Library/LaunchAgents/$PLIST_LABEL.plist"

if [[ -f "$LAUNCH_AGENT" ]]; then
    USER_UID="$(id -u)"
    launchctl bootout "gui/$USER_UID" "$LAUNCH_AGENT" 2>/dev/null || launchctl unload "$LAUNCH_AGENT" 2>/dev/null || true
    rm -f "$LAUNCH_AGENT"
fi

pkill -f "$APP_BIN" 2>/dev/null || true
rm -rf "$APP_DIR"
rm -rf "$HOME/.local/share/ai-usage-panel"

echo "削除しました（キャッシュ ~/.cache/ai-usage-panel は残してあります。不要なら消してください）"
