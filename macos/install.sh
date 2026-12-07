#!/usr/bin/env bash
# AI Usage menu bar app — installer (macOS)
#   ./install.sh                ビルドして ~/Applications/AI Usage.app を設置・起動・自動起動登録
#   ./install.sh --no-autostart ログイン時の自動起動（LaunchAgent）を登録しない
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "このスクリプトは macOS 専用です。Ubuntu/GNOME ではリポジトリ直下の ./install.sh を使ってください。"
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
COLLECTOR_SRC="$REPO_ROOT/collector/ai_usage.py"
SWIFT_SRC="$SCRIPT_DIR/AIUsageApp.swift"

SHARE_DIR="$HOME/.local/share/ai-usage-panel"
APP_DIR="$HOME/Applications/AI Usage.app"
APP_BIN="$APP_DIR/Contents/MacOS/AIUsage"
APP_RES="$APP_DIR/Contents/Resources"
PLIST_LABEL="local.yazawa.ai-usage"
LAUNCH_AGENT="$HOME/Library/LaunchAgents/$PLIST_LABEL.plist"

NO_AUTOSTART=0
for arg in "$@"; do
    case "$arg" in
        --no-autostart) NO_AUTOSTART=1 ;;
        -h|--help)
            echo "使い方: $0 [--no-autostart]"
            exit 0
            ;;
        *)
            echo "不明なオプション: $arg"
            exit 1
            ;;
    esac
done

# 1. Check required tools
if ! command -v swiftc >/dev/null 2>&1; then
    echo "swiftc が見つかりません。Xcode Command Line Tools をインストールしてください:"
    echo "  xcode-select --install"
    exit 1
fi

PYTHON_BIN=""
for cand in /opt/homebrew/bin/python3 /usr/local/bin/python3 /usr/bin/python3; do
    if [[ -x "$cand" ]]; then
        PYTHON_BIN="$cand"
        break
    fi
done
if [[ -z "$PYTHON_BIN" ]]; then
    echo "python3 が見つかりません。Xcode Command Line Tools または Homebrew で入れてください。"
    exit 1
fi

# 2. Install collector
mkdir -p "$SHARE_DIR"
install -m 0755 "$COLLECTOR_SRC" "$SHARE_DIR/ai_usage.py"
echo "コレクタを設置: $SHARE_DIR/ai_usage.py"

# 3. Initial collection test
echo "--- 初回取得テスト（macOS Keychain の許可ダイアログが出たら「常に許可」を押してください）"
"$PYTHON_BIN" "$SHARE_DIR/ai_usage.py" --write-cache >/dev/null || true
"$PYTHON_BIN" - "$HOME/.cache/ai-usage-panel/usage.json" <<'PY'
import json, os, sys
path = sys.argv[1]
if not os.path.isfile(path):
    print("  NG  キャッシュファイルが生成されませんでした")
    sys.exit(0)
doc = json.load(open(path, encoding="utf-8"))
for p in doc.get("providers", []):
    if p.get("windows"):
        desc = " / ".join(
            f"{w['label']} 残り{w['remaining_pct']:.0f}%" for w in p["windows"])
        rc = p.get("reset_credits")
        if isinstance(rc, dict) and rc.get("available") is not None:
            desc += f" / 残りリセット回数 {rc['available']}回"
        print(f"  OK  {p['label']}: {desc}  (取得元: {p['source']})")
    else:
        print(f"  NG  {p['label']}: {p.get('error', '不明')}")
PY

# 4. Stop existing instance before replacing binary
pkill -f "$APP_BIN" 2>/dev/null || true
sleep 0.3

# 5. Build .app bundle
echo "--- ネイティブ macOS アプリをビルド中..."
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_RES"
install -m 0755 "$COLLECTOR_SRC" "$APP_RES/ai_usage.py"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ja</string>
    <key>CFBundleExecutable</key>
    <string>AIUsage</string>
    <key>CFBundleIdentifier</key>
    <string>local.yazawa.ai-usage</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>AI Usage</string>
    <key>CFBundleDisplayName</key>
    <string>AI Usage</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>12.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

swiftc -O -parse-as-library \
    -framework AppKit -framework SwiftUI \
    "$SWIFT_SRC" \
    -o "$APP_BIN"

# Ad-hoc sign so macOS Keychain remembers permission across launches
codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true

echo "アプリを設置: $APP_DIR"

# 6. Register LaunchAgent for login auto-start
if [[ "$NO_AUTOSTART" -eq 0 ]]; then
    mkdir -p "$HOME/Library/LaunchAgents"
    cat > "$LAUNCH_AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$PLIST_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP_BIN</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
EOF
    USER_UID="$(id -u)"
    launchctl bootout "gui/$USER_UID" "$LAUNCH_AGENT" 2>/dev/null || true
    launchctl bootstrap "gui/$USER_UID" "$LAUNCH_AGENT" 2>/dev/null || launchctl load -w "$LAUNCH_AGENT" 2>/dev/null || true
    echo "自動起動を登録: $LAUNCH_AGENT"
fi

# 7. Launch app (if not already started by LaunchAgent)
sleep 0.5
if ! pgrep -f "$APP_BIN" >/dev/null 2>&1; then
    open "$APP_DIR"
fi

echo "---"
echo "完了しました！メニューバー右上に「C ..% · X ..% · G ..%」が表示されます。"
echo "クリックで詳細カード（残り残量・残りリセット回数・リセットまでの時間）が開きます。"
echo "アンインストール: $SCRIPT_DIR/uninstall.sh"
