#!/usr/bin/env bash
# slog.sh <log> [lines]: the end of one of Steam's own logs on the phone, such as gameprocess_log or console_log.
cd "$(dirname "$0")/.." || exit 1
export PYMOBILEDEVICE3_UDID=$(cat .phone) NO_COLOR=1 MSYS_NO_PATHCONV=1
timeout 25 ./venv/Scripts/pymobiledevice3.exe apps pull "$(cat .phone-app)" "Library/Application Support/home/Steam/logs/$1.txt" "logs/$1.txt" >/dev/null 2>&1
tail -"${2:-15}" "logs/$1.txt" | cut -c1-300
