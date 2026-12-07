# AI Usage パネルウィジェット（Ubuntu GNOME / macOS）

Claude Code・Codex・Antigravity (Gemini) の **残り使用上限（5時間 / 週）** と **残りリセット回数（Codex）** を、トップバー / メニューバーに常時表示するウィジェットです。

トップバー / メニューバー表示（各サービスの「一番きつい窓」の残り。5時間があれば5時間、無ければ週）:

```
C 98% · X 92% · G 52%
```

- 残量に応じて色が変わります（緑 `>50%` / 黄 `21–50%` / 赤 `≤20%`）。
- クリックするとカード型のポップアップが開き、全窓のプログレスバー・残り％・リセットまでのカウントダウン・Codex の残りリセット回数・Antigravity の Claude/GPT 枠が表示されます。
- ライト / ダーク外観に自動追従します。

## インストール

リポジトリを clone して `./install.sh` を実行すると、OS（macOS / Linux）を自動判別してセットアップします。

```bash
git clone https://github.com/RPbeee/ai-usage-panel.git
cd ai-usage-panel
./install.sh
```

### macOS（MacBook Air / Apple Silicon・Intel 両対応、macOS 12+）

- 前提: Xcode Command Line Tools（`swiftc` と `python3`）。未導入なら `xcode-select --install` を先に実行してください。
- `./install.sh` がネイティブメニューバーアプリ（`~/Applications/AI Usage.app`）をビルド・起動し、ログイン時自動起動（`~/Library/LaunchAgents/local.yazawa.ai-usage.plist`）を登録します。
  - 自動起動が不要な場合: `./install.sh --no-autostart`
- 初回実行時に macOS のキーチェーンアクセス許可ダイアログが出た場合は **「常に許可」** を選ぶと、以後は自動更新されます。
- MacBook Air のスリープ復帰時にも自動で最新残量を取得します。
- 右クリックメニューから「今すぐ更新」「キャッシュ JSON を Finder で表示」「終了」が使えます。

### Ubuntu / GNOME

- GNOME 45 以降: GNOME Shell 拡張（`ai-usage@yazawa.local`）が入り有効化されます。**Wayland の場合は一度ログアウト→ログイン**で表示されます。
- GNOME 44 以下: `./install.sh --argos` で Argos プラグインとして導入できます。

### アンインストール / 診断

```bash
./uninstall.sh
./diagnose.sh
```

## 数字の取り方（すべて公式の残量ソースを参照）

| サービス | 取得方法 | 備考 |
|---|---|---|
| Claude | `GET api.anthropic.com/api/oauth/usage`（Linux: `~/.claude/.credentials.json`、macOS: Keychain `"Claude Code-credentials"` または `~/.claude/.credentials.json`） | 失敗時は `claude -p "/usage"` のテキストを解析 |
| Codex | `GET chatgpt.com/backend-api/wham/usage`（`~/.codex/auth.json` または macOS Keychain `"Codex Auth"`） | 残りリセット回数（`rate_limit_reset_credits`）も取得。失敗時は `~/.codex/sessions/**/rollout-*.jsonl` の最新 `rate_limits` にフォールバック |
| Gemini (Antigravity) | `agy -p "/usage" --output-format json` | CLI 自身が答える読み取り専用コマンド。**モデル呼び出しなし（0トークン）で枠は消費しません**。Gemini 枠と Claude/GPT 枠の両方を取得 |

- 更新間隔: 5分ごとに自動取得（手動の「今すぐ更新」でも即時取得）。
- 取得失敗時は **前回の値を「古い値」表示（`!` マーク）で残す**ため、一時的なオフライン時でもバーが空になりません。

## プライバシー

- トークンは各 CLI がローカル（ファイルまたは macOS Keychain）に保存しているものを読み取るだけで、送信先は各公式エンドポイントのみです。
- Antigravity は認証情報に直接触れず、公式 CLI の読み取り専用コマンドのみを呼び出します。

## コレクタ単体利用

`collector/ai_usage.py` は Python 3 標準ライブラリのみで単体動作します:

```bash
python3 ~/.local/share/ai-usage-panel/ai_usage.py --json    # 統一JSON出力
python3 ~/.local/share/ai-usage-panel/ai_usage.py --argos   # Argos / SwiftBar 形式
```

キャッシュは `~/.cache/ai-usage-panel/usage.json` に保存されます。

## 構成

```text
ai-usage-panel/
├── install.sh / uninstall.sh / diagnose.sh   OS自動判別エントリポイント
├── collector/
│   └── ai_usage.py                           共通コレクタ（Linux / macOS）
├── macos/
│   ├── AIUsageApp.swift                      ネイティブ macOS メニューバーアプリ (AppKit + SwiftUI)
│   └── install.sh / uninstall.sh / diagnose.sh
├── gnome/
│   ├── extension/ai-usage@yazawa.local/      GNOME Shell 拡張（GNOME 45+）
│   ├── argos/ai-usage.1r.5m+.py              Argos プラグイン（旧 GNOME 向け）
│   └── install.sh / uninstall.sh / diagnose.sh
└── tests/
    ├── test_parsers.py                       パーサ・Keychain デコード等の単体テスト
    └── fixtures/
```

## テスト

```bash
python3 tests/test_parsers.py
```
