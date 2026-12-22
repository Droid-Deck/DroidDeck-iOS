#!/bin/bash
# Valve's steamwebhelper.sh runs "taskset 0x7c .../steamwebhelper args": drop the Deck core mask and add flags here.
shift; prog=$1; shift
case $prog in
  */steamwebhelper) exec "$prog" "$@" --disable-hang-monitor $WEBHELPER_EXTRA_ARGS ;;
  *) exec "$prog" "$@" ;;
esac
