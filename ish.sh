#!/usr/bin/env bash
# ish.sh <command...>: run a command in the iPhone's Linux over USB (needs "usbmux forward 2222 2222" and dropbear running)
D="$(cd "$(dirname "$0")" && pwd)"
exec ssh -i "$D/ssh_key" -p 2222 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$D/known_hosts" -o ConnectTimeout=8 -o LogLevel=ERROR root@127.0.0.1 "$@"
