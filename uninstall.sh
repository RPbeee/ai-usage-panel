#!/usr/bin/env bash
# AI Usage panel widget — cross-platform uninstaller (macOS / Ubuntu GNOME)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
case "$(uname -s)" in
    Darwin) exec "$ROOT/macos/uninstall.sh" "$@" ;;
    Linux)  exec "$ROOT/gnome/uninstall.sh" "$@" ;;
    *)
        echo "未対応の OS です: $(uname -s)"
        exit 1
        ;;
esac
