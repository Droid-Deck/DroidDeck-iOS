#!/bin/sh
# Waits for the updating client to exit, then starts Steam on the visible desktop.
while ! grep -q "== steam exited" /steam-run.log; do sleep 1; done
cp /steam-run.log /steam-update.log
pkill -f run-steam-ios.sh; pkill -x steam; pkill -x steamwebhelper; sleep 2
sh /steam-start.sh
echo "handover $(date +%T)" >> /handover.log
