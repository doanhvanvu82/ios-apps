#!/usr/bin/env bash
#
# Phân loại game trong ~/Documents/Game/Games:
#   game chơi được       → di chuyển sang ~/Documents/Game/Not copied/
#   game chưa chơi được  → giữ nguyên ở ~/Documents/Game/Games/
#
#   ./phan_loai_game.sh            phân loại và di chuyển luôn
#   ./phan_loai_game.sh --dry-run  xem kế hoạch, không di chuyển
#
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 "$ROOT/apps/GameHub/tools/organize_games.py" "$@"
