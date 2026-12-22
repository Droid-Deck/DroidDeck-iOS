#!/usr/bin/env bash
# iPhone dev helper: iphone.sh ready|shot [file]|launch <bundle>|kill <bundle>|ps|install <ipa>|log [secs]|info
cd "$(dirname "$0")" || exit 1
export NO_COLOR=1
P=./venv/Scripts/pymobiledevice3.exe
service() {
  ./venv/Scripts/python.exe mux_probe.py 2>/dev/null | grep -q DeviceID && return 0
  powershell.exe -NoProfile -Command '$p=Get-AppxPackage AppleInc.AppleDevices; $a=(Get-AppxPackageManifest $p).Package.Applications.Application|Select-Object -First 1; Start-Process "shell:AppsFolder\$($p.PackageFamilyName)!$($a.Id)"'
  for _ in 1 2 3 4 5 6 7 8 9 10; do ./venv/Scripts/python.exe mux_probe.py 2>/dev/null | grep -q DeviceID && return 0; sleep 1; done
  echo "iPhone not visible: check the cable and that it is unlocked" >&2; return 1
}
service || exit 1
cmd=${1:-ready}; shift 2>/dev/null
case $cmd in
  ready) timeout 80 $P mounter auto-mount 2>&1 | tail -1 | sed 's/.*INFO //;s/.*ERROR //' ;;
  shot) timeout 45 $P developer dvt screenshot --userspace "${1:-shots/$(date +%H%M%S).png}" ;;
  launch) timeout 45 $P developer dvt launch --userspace "$1" ;;
  kill) timeout 45 $P developer dvt pkill --userspace --bundle "$1" ;;
  ps) timeout 45 $P developer dvt proclist --userspace ;;
  install) timeout 500 $P apps install --developer "$1" ;;
  log) timeout "${1:-10}" $P syslog live ;;
  info) timeout 25 $P lockdown info ;;
  *) sed -n 2p "$0"; exit 2 ;;
esac
