#!/usr/bin/env bash
# AI Usage ウィジェット診断スクリプト (Ubuntu / GNOME)
# 使い方: ./diagnose.sh 2>&1 | tee diag.txt
# ※ トークンの中身は一切出力しません（ファイルの有無とサイズだけ）
echo "===== 基本情報 ====="
date
echo "OS: $(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d= -f2)"
echo "セッション: XDG_SESSION_TYPE=${XDG_SESSION_TYPE:-?}  DESKTOP=${XDG_CURRENT_DESKTOP:-?}"
gnome-shell --version 2>/dev/null || echo "gnome-shell: 見つからない"
python3 --version 2>/dev/null

echo
echo "===== CLI の有無 ====="
for c in claude codex agy; do
    if command -v "$c" >/dev/null; then echo "$c: $(command -v "$c")  $($c --version 2>/dev/null | head -1)"; else echo "$c: PATHに無い"; fi
done
ls -l "$HOME/.local/bin/agy" "$HOME/.antigravity/bin/agy" 2>/dev/null | sed 's/^/  候補: /'

echo
echo "===== 認証ファイルの有無（中身は見ません） ====="
for f in "$HOME/.claude/.credentials.json" "$HOME/.codex/auth.json"; do
    if [[ -f "$f" ]]; then echo "あり ($(stat -c%s "$f") bytes): $f"; else echo "なし: $f"; fi
done
echo "codex sessions: $(find "$HOME/.codex/sessions" -name 'rollout-*.jsonl' 2>/dev/null | wc -l) 件"

echo
echo "===== コレクタ単体実行 ====="
COLLECTOR="$HOME/.local/share/ai-usage-panel/ai_usage.py"
[[ -f "$COLLECTOR" ]] || COLLECTOR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/collector/ai_usage.py"
echo "使用コレクタ: $COLLECTOR"
timeout 240 python3 "$COLLECTOR" --write-cache || echo "(コレクタ終了コード: $?)"

echo
echo "===== 拡張の状態 ====="
UUID="ai-usage@yazawa.local"
ls -ld "$HOME/.local/share/gnome-shell/extensions/$UUID" 2>/dev/null || echo "拡張フォルダなし（未インストール）"
gnome-extensions show "$UUID" 2>&1 | grep -E '名前|Name|状態|State|バージョン|有効|Error' || gnome-extensions show "$UUID" 2>&1 | head -20
echo "有効な拡張一覧:"; gnome-extensions list --enabled 2>/dev/null | sed 's/^/  /'

echo
echo "===== GNOME Shell のログ（AI Usage / ai-usage 関連、直近） ====="
journalctl --user -b 0 --no-pager 2>/dev/null | grep -iE 'ai-usage|AI Usage|yazawa' | tail -20 || echo "(journalctl --user で取れませんでした)"
journalctl -b 0 --no-pager 2>/dev/null | grep -iE 'ai-usage@yazawa|AI Usage' | tail -20

echo
echo "===== Argos を使っている場合 ====="
ls -l "$HOME/.config/argos/" 2>/dev/null || echo "~/.config/argos なし"
gnome-extensions list 2>/dev/null | grep -i argos || echo "argos拡張: 一覧に無い"

echo
echo "===== 診断おわり ====="
