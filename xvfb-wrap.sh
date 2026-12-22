#!/bin/sh
# Wraps Alpine's Xvfb: LinuxRunner starts it with "-extension GLX", but Steam needs GLX visuals.
n=$#; prev=
while [ $n -gt 0 ]; do
  a=$1; shift; n=$((n-1))
  if [ $n -gt 0 ] && [ "$a" = -extension ] && [ "$1" = GLX ]; then a=+extension; fi
  set -- "$@" "$a"
done
exec /usr/bin/Xvfb.real "$@"
