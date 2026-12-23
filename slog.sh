#!/usr/bin/env bash
# slog.sh <log> [lines]: the end of one of Steam's own logs on the phone, such as gameprocess_log or console_log.
cd "$(dirname "$0")" || exit 1
export NO_COLOR=1 MSYS_NO_PATHCONV=1
timeout 25 ./venv/Scripts/pymobiledevice3.exe apps pull dev.macprobe.app.8XFZ738A9L "Library/Application Support/home/Steam/logs/$1.txt" "macprobe/$1.txt" >/dev/null 2>&1
tail -"${2:-15}" "macprobe/$1.txt" | cut -c1-300
