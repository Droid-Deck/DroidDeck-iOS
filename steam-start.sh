#!/bin/sh
# Runs in the phone's Alpine: steam-start.sh [steam args]. Virtual display, window manager and Valve's ARM client.
sh /chroot-setup.sh >/dev/null 2>&1
R=/deb
C="chroot $R /usr/bin/env -i PATH=/usr/local/bin:/usr/bin:/bin HOME=/root LANG=en_US.UTF-8 DISPLAY=:0"
ulimit -n 65536 2>/dev/null || ulimit -n 4096
if false && ! pgrep -x Xvfb >/dev/null; then
  rm -f $R/tmp/.X0-lock $R/tmp/.X11-unix/X0
  setsid $C Xvfb :0 -screen 0 1280x800x24 -nolisten tcp -ac >/xvfb.log 2>&1 </dev/null &
  sleep 3
  setsid $C openbox >/openbox.log 2>&1 </dev/null &
fi
mkdir -p $R/run/dbus; [ -s $R/etc/machine-id ] || $C dbus-uuidgen --ensure=/etc/machine-id
[ "$1" = nosteam ] && exit 0
cat > $R/usr/local/bin/run-steam-ios.sh <<'X'
#!/bin/bash
root=$HOME/.local/share/Steam
export DISPLAY=${STEAM_DISPLAY:-:1} LANG=en_US.UTF-8 STEAM_RUNTIME=1 STEAM_STEAMRT_RECURSION_GUARD=1
export LD_LIBRARY_PATH=$root/steamrtarm64:$root/steamrtarm64/panorama
export XDG_RUNTIME_DIR=/tmp/xdg-steam
if [ "${STEAM_GPU:-1}" = 1 ]; then
  cef=(-cef-force-gpu -cef-use-gl=angle -cef-use-angle=gles-egl)
  export WEBHELPER_EXTRA_ARGS="--ignore-gpu-blocklist"
else
  export LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe
  cef=(-cef-disable-gpu -cef-disable-gpu-compositing)
fi
mkdir -p $XDG_RUNTIME_DIR; chmod 700 $XDG_RUNTIME_DIR
eval "$(dbus-launch --sh-syntax)"
export LD_PRELOAD=/usr/local/lib/iosshim.so; ulimit -n 4096; cd $root; export PATH=/usr/local/bin:/usr/bin:/bin
channel=(); [ -s package/beta ] && channel=(-clientbeta "$(cat package/beta)")  # Steam deletes it for accounts on the public channel
for i in 1 2 3; do
  echo "== starting steam $*"
  $root/steamrtarm64/steam "${channel[@]}" -no-cef-sandbox -cef-ozone-platform=x11 "${cef[@]}" "$@"
  rc=$?; echo "== steam exited rc=$rc $(date +%T)"; [ $rc = 42 ] || break
done
X
chmod +x $R/usr/local/bin/run-steam-ios.sh
setsid chroot $R /usr/bin/su - steam -c "STEAM_DISPLAY=$(cat /steam-display 2>/dev/null || echo :1) STEAM_GPU=${STEAM_GPU:-1} /usr/local/bin/run-steam-ios.sh $*" >/steam-run.log 2>&1 </dev/null &
echo started
