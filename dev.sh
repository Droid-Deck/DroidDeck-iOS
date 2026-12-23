#!/usr/bin/env bash
# dev.sh: build the app's code, copy what changed to the iPhone over USB, start it unlocked from this PC, show the log. Nothing is signed: the
# installed app uses the code in its Documents/dev in place of its own. The app's id on the phone is in .phone-app, and the iPhone's UDID in .phone.
#   dev.sh [secs]        build, copy, start, wait secs (default 8)
#   dev.sh run [secs]    start again without building
#   dev.sh wait          unlock the app when it is opened on the iPhone
#   dev.sh windows       copy Wine (wine/make.sh) and its files to the iPhone
#   dev.sh login         once: sign in with an Apple ID for signing; the password is typed there and kept in the system's credential store
#   dev.sh install [ipa] sign the app (built now, or the IPA given) and install it on the iPhone over USB
#   dev.sh clean        remove both from the iPhone, so that the app uses what it came with
cd "$(dirname "$0")" || exit 1
export NO_COLOR=1 MSYS_NO_PATHCONV=1 PHONE=$(cat .phone)
[ -n "$PHONE" ] || { echo "put the iPhone's UDID into .phone"; exit 1; }
export PYMOBILEDEVICE3_UDID=$PHONE
B=$(cat .phone-app) PY=./venv/Scripts/python.exe
mkdir -p logs shots

start() {
  # A crash is shown in logs/jit.log if Documents/debugger.txt is on the phone; otherwise see tools/crash.sh.
  [ -s logs/jit.pid ] && kill "$(cat logs/jit.pid)" 2>/dev/null
  $PY tools/jit_host.py "$B" > logs/jit.log 2>&1 & echo $! > logs/jit.pid; disown
  for _ in $(seq 120); do grep -qE "attached to|attach refused|launch failed|did not start|forward exited" logs/jit.log && break; sleep 0.5; done
  sleep "${1:-8}"
  cat logs/jit.log
  for f in shell.log probe.log; do timeout 25 $PY tools/pull.py Documents/$f logs/$f >/dev/null 2>&1; done
  cat logs/shell.log
}
install() { CARGO_TARGET_DIR=$(pwd -W 2>/dev/null || pwd)/build/install cargo run -q --release --manifest-path tools/install/Cargo.toml -- "$@"; }
case $1 in
  login) install login ;;
  install)
    [ -n "$2" ] || bash build.sh || exit 1
    team=$(install "${2:-build/DroidDeck.ipa}") || exit 1
    echo "com.droiddeck.ios.$team" | tee .phone-app ;;
  run) start "$2" ;;
  wait) $PY tools/jit_host.py "$B" wait ;;
  windows)
    $PY wine/pack.py --folder "${MADEIRA_SRC:-D:/dd-ios-wine/Madeira}/app/Madeira" && (cd wine/out/pack && find . -type f | cut -c3-) > logs/files.txt
    $PY tools/push_tree.py "$B" wine/out/pack logs/files.txt Documents/windows only ;;
  clean) for f in dev/app.dylib dev/libMacShim.dylib dev/angle.metal windows/version; do $PY tools/rm.py Documents/$f 2>/dev/null; done ;;
  *)
    bash build.sh code || { echo "build failed"; exit 1; }
    printf 'app.dylib\nlibMacShim.dylib\n' > logs/files.txt
    $PY tools/push_tree.py "$B" build logs/files.txt Documents/dev && start "$1" ;;
esac
