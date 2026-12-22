#!/bin/bash
# Answers "lsof ... -i TCP@127.0.0.1:<port>" from the socket owners iosshim.so records.
for a in "$@"; do case $a in TCP@127.0.0.1:*) port=${a##*:} ;; esac; done
[ -n "$port" ] || exec /usr/bin/lsof.real "$@"
read -r pid ppid uid peer 2>/dev/null < "/tmp/iosnet/p$port" || exit 1
[ -d "/proc/$pid" ] || exit 1
printf 'p%s\nR%s\nu%s\nn127.0.0.1:%s->127.0.0.1:%s\n' "$pid" "$ppid" "$uid" "$port" "$peer"
