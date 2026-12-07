#!/usr/bin/env bash
# AI Usage ウィジェット診断スクリプト (macOS)
# 使い方: ./diagnose.sh 2>&1 | tee diag.txt
# ※ トークンの中身は一切出力しません（ファイルやKeychain項目の有無だけ）

echo "===== 基本情報 ====="
date
sw_vers 2>/dev/null || uname -a
echo "Arch: $(uname -m)"
swiftc --version 2>/dev/null | head -1 || echo "swiftc: 見つからない"
python3 --version 2>/dev/null || echo "python3: 見つからない"

echo
echo "===== CLI の有無 ====="
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$HOME/.antigravity/bin:$PATH"
for c in claude codex agy; do
    if command -v "$c" >/dev/null 2>&1; then
        echo "$c: $(command -v "$c")  $($c --version 2>/dev/null | head -1)"
    else
        echo "$c: PATHに無い"
    fi
done

echo
echo "===== 認証ファイル / Keychain の有無（中身は見ません） ====="
for f in "$HOME/.claude/.credentials.json" "$HOME/.codex/auth.json"; do
    if [[ -f "$f" ]]; then
        echo "あり ($(stat -f%z "$f") bytes): $f"
    else
        echo "なし: $f"
    fi
done
for svc in "Claude Code-credentials" "Codex Auth"; do
    if /usr/bin/security find-generic-password -s "$svc" >/dev/null 2>&1; then
        echo "Keychain あり: $svc"
    else
        echo "Keychain なし: $svc"
    fi
done
echo "codex sessions: $(find "$HOME/.codex/sessions" -name 'rollout-*.jsonl' 2>/dev/null | wc -l | tr -d ' ') 件"

echo
echo "===== コレクタ単体実行 ====="
COLLECTOR="$HOME/.local/share/ai-usage-panel/ai_usage.py"
[[ -f "$COLLECTOR" ]] || COLLECTOR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/collector/ai_usage.py"
echo "使用コレクタ: $COLLECTOR"
python3 "$COLLECTOR" --write-cache || echo "(コレクタ終了コード: $?)"

echo
echo "===== アプリ / LaunchAgent の状態 ====="
APP_DIR="$HOME/Applications/AI Usage.app"
ls -ld "$APP_DIR" 2>/dev/null || echo "アプリ未インストール: $APP_DIR"
ls -l "$HOME/Library/LaunchAgents/local.yazawa.ai-usage.plist" 2>/dev/null || echo "LaunchAgent なし"
pgrep -fl "AI Usage.app/Contents/MacOS/AIUsage" 2>/dev/null || echo "プロセス未起動"

echo
echo "===== 診断おわり ====="
