#!/bin/sh
# Runs in the phone's Alpine: mounts what the Debian root at /deb needs.
R=/deb
grep -q " $R/proc " /proc/mounts || mount -t proc proc $R/proc
grep -q " $R/sys " /proc/mounts || mount -t sysfs sysfs $R/sys
mkdir -p $R/dev/pts $R/dev/shm $R/tmp $R/run
[ -c $R/dev/null ] || { for d in null:1:3 zero:1:5 full:1:7 random:1:8 urandom:1:9 tty:5:0 ptmx:5:2; do IFS=: read n a b <<X
$d
X
rm -f $R/dev/$n; mknod -m 666 $R/dev/$n c $a $b; done; }
grep -q " $R/dev/pts " /proc/mounts || mount -t devpts devpts $R/dev/pts
# /dev/shm stays a plain folder: the tmpfs here refuses ftruncate, and unmounting it crashed LinuxRunner
chmod 1777 $R/tmp $R/dev/shm
cat /etc/resolv.conf > $R/etc/resolv.conf
ls -la $R/dev | head -20; grep deb /proc/mounts
