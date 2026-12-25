#!/bin/bash
# Installs the app with a small library in simulators, runs the self-test and takes screenshots. usage: simulate.sh "<stages>"
set -uo pipefail
cd "$(dirname "$0")/.."; ST=" $1 "; A=$PWD/DD/Build/Products/Debug-iphonesimulator/Overtone.app; ID=com.roxvier.overtone; O=$PWD/out; mkdir -p "$O/shots"
[ -d "$A" ] || { echo "no app"; exit 1; }
FX=$PWD/fx; mkdir -p "$FX"; git fetch -q --depth 1 origin fixtures && git show FETCH_HEAD:fixtures.tgz | tar xz -C "$FX"
udid() { xcrun simctl list devices available | grep -F "    $1 (" | head -1 | grep -oE '[0-9A-F-]{36}'; }
boot() { U=$(udid "$1"); [ -n "$U" ] || { echo "no $1"; return 1; }; xcrun simctl boot "$U" 2>/dev/null; xcrun simctl bootstatus "$U" -b >/dev/null 2>&1; xcrun simctl status_bar "$U" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 2>/dev/null; xcrun simctl install "$U" "$A" || return 1; D=$(xcrun simctl get_app_container "$U" $ID data); mkdir -p "$D/Documents"; cp -R "$FX/library/" "$D/Documents/"; mkdir -p "$D/tmp"; cp -R "$FX/archives" "$D/tmp/"; echo "booted $1 $U"; }
run() { xcrun simctl terminate "$U" $ID 2>/dev/null; xcrun simctl launch "$U" $ID -demo "$1" -AppleLanguages "($2)" -AppleLocale "${2//-/_}" > /dev/null; }
crashes() { find ~/Library/Logs/DiagnosticReports -name 'Overtone*' -newer "$O/start" -exec cp {} "$O/" \; 2>/dev/null; }
shot() { run "$2" "$3"; sleep "${4:-9}"; xcrun simctl io "$U" screenshot --type=png "$O/shots/$1.png" >/dev/null 2>&1 || echo "shot $1 failed"; }
touch "$O/start"
if [[ $ST == *" help "* ]]; then { xcrun simctl help; xcrun simctl help ui; xcrun simctl help io; xcrun simctl help spawn; xcrun devicectl help 2>&1 | head -40; } > "$O/simctl.txt" 2>&1; fi
if [[ $ST == *" test "* ]]; then
  boot "iPhone 18 Pro" && { run selftest zh-Hans; for i in $(seq 1 100); do sleep 3; tail -1 "$D/Documents/selftest.txt" 2>/dev/null | grep -q DONE && break; xcrun simctl spawn "$U" launchctl list 2>/dev/null | grep -q "$ID" || { echo "app is gone"; break; }; done; cp "$D/Documents/selftest.txt" "$O/" 2>/dev/null; xcrun simctl spawn "$U" log show --last 8m --predicate 'process == "Overtone" AND messageType >= error' --style compact 2>/dev/null | grep -v "^Timestamp" | cut -c1-300 | sort -k5 -u | tail -60 > "$O/errors.txt"; }
fi
if [[ $ST == *" shots "* ]]; then
  while read -r dev name what lang look; do
    [ -z "$dev" ] && continue; d=${dev//_/ }; if [ "$d" != "${cur:-}" ]; then boot "$d" || continue; cur=$d; fi
    xcrun simctl ui "$U" appearance "${look:-light}"; shot "$name" "$what" "$lang"
  done < .github/shots
fi
crashes; rm "$O/start"; for f in "$O"/shots/*.png; do sips -Z 1400 "$f" >/dev/null 2>&1; done; ls "$O"
