#!/usr/bin/env bash
# AI Usage panel widget — installer (Ubuntu / GNOME)
#   ./install.sh           GNOME 45+ は拡張、古い GNOME は案内を表示
#   ./install.sh --argos   Argos プラグインとして入れる（GNOME 42 等向け）
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
COLLECTOR_SRC="$REPO_ROOT/collector/ai_usage.py"
UUID="ai-usage@yazawa.local"
EXT_SRC="$SCRIPT_DIR/extension/$UUID"
EXT_DST="$HOME/.local/share/gnome-shell/extensions/$UUID"
SHARE_DIR="$HOME/.local/share/ai-usage-panel"

command -v python3 >/dev/null || { echo "python3 が必要です: sudo apt install python3"; exit 1; }

mkdir -p "$SHARE_DIR"
install -m 0755 "$COLLECTOR_SRC" "$SHARE_DIR/ai_usage.py"
echo "コレクタを設置: $SHARE_DIR/ai_usage.py"

echo "--- 初回取得テスト（各サービスのログイン状態がここで分かります）"
python3 "$SHARE_DIR/ai_usage.py" --write-cache >/dev/null || true
python3 - "$HOME/.cache/ai-usage-panel/usage.json" <<'PY'
import json, os, sys
path = sys.argv[1]
if not os.path.isfile(path):
    print("  NG  キャッシュファイルが生成されませんでした")
    sys.exit(0)
doc = json.load(open(path, encoding="utf-8"))
for p in doc["providers"]:
    if p["windows"]:
        desc = " / ".join(
            f"{w['label']} 残り{w['remaining_pct']:.0f}%" for w in p["windows"])
        rc = p.get("reset_credits")
        if isinstance(rc, dict) and rc.get("available") is not None:
            desc += f" / 残りリセット回数 {rc['available']}回"
        print(f"  OK  {p['label']}: {desc}  (取得元: {p['source']})")
    else:
        print(f"  NG  {p['label']}: {p.get('error', '不明')}")
PY

if [[ "${1:-}" == "--argos" ]]; then
    mkdir -p "$HOME/.config/argos"
    install -m 0755 "$SCRIPT_DIR/argos/ai-usage.1r.5m+.py" "$HOME/.config/argos/ai-usage.1r.5m+.py"
    echo "---"
    echo "Argos プラグインを設置しました: ~/.config/argos/ai-usage.1r.5m+.py"
    echo "Argos 本体が未導入なら先に入れてください:"
    echo "  git clone https://github.com/p-e-w/argos"
    echo "  cp -r argos/argos@pew.worldwidemann.com ~/.local/share/gnome-shell/extensions/"
    echo "  gnome-extensions enable argos@pew.worldwidemann.com"
    echo "Wayland の場合は一度ログアウト→ログインすると表示されます。"
    exit 0
fi

GNOME_VER=0
if command -v gnome-shell >/dev/null; then
    GNOME_VER="$(gnome-shell --version | grep -oE '[0-9]+' | head -1)"
fi

if [[ "$GNOME_VER" -ge 45 ]]; then
    mkdir -p "$(dirname "$EXT_DST")"
    rm -rf "$EXT_DST"
    cp -r "$EXT_SRC" "$EXT_DST"
    install -m 0755 "$COLLECTOR_SRC" "$EXT_DST/ai_usage.py"
    # 検出した GNOME バージョンを metadata の対応リストに必ず含める
    python3 - "$EXT_DST/metadata.json" "$GNOME_VER" <<'PY'
import json, sys
path, ver = sys.argv[1], sys.argv[2]
meta = json.load(open(path, encoding="utf-8"))
versions = [str(v) for v in meta.get("shell-version", [])]
if ver and ver != "0" and ver not in versions:
    versions.append(ver)
    meta["shell-version"] = sorted(versions, key=int)
    json.dump(meta, open(path, "w", encoding="utf-8"), ensure_ascii=False)
    print(f"metadata.json の shell-version に {ver} を追加しました")
PY
    gnome-extensions enable "$UUID" 2>/dev/null || true
    echo "---"
    echo "GNOME拡張を設置しました: $EXT_DST"
    echo "拡張の状態（※再ログイン前は前回の古い状態が表示されることがあります）:"
    gnome-extensions show "$UUID" 2>/dev/null | grep -E '状態|State' || true
    echo "トップバー右側に「C ..% · X ..% · G ..%」が出ます。"
    echo "Wayland の場合は一度ログアウト→ログインしないと拡張が読み込まれません。"
    echo "確認: gnome-extensions show $UUID"
else
    echo "---"
    echo "GNOME $GNOME_VER は拡張版（45+）の対象外です。Argos 版を使ってください:"
    echo "  ./install.sh --argos"
fi
