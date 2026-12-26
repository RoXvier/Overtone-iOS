#!/bin/bash
# Installs the app with a small library in simulators, runs the self-test and takes screenshots. usage: simulate.sh "<stages>"
set -uo pipefail
cd "$(dirname "$0")/.."; ST=" $1 "; A=$PWD/DD/Build/Products/Debug-iphonesimulator/Overtone.app; ID=com.roxvier.overtone; O=$PWD/out; mkdir -p "$O/shots"
[ -d "$A" ] || { echo "no app"; exit 1; }
FX=$PWD/fx; mkdir -p "$FX"; git fetch -q --depth 1 origin fixtures && git show FETCH_HEAD:fixtures.tgz | tar xz -C "$FX"
udid() { xcrun simctl list devices available | grep -F "    $1 (" | head -1 | grep -oE '[0-9A-F-]{36}'; }
last() { local n=$1; if [ -z "$(udid "$n")" ]; then case $n in "iPhone 18 Pro") n="iPhone 17 Pro";; esac; fi; echo "$n"; }
note() { echo "$(date -u +%T) $*" | tee -a "$O/progress.txt"; }
post() { [ -n "${GH_TOKEN:-}" ] && .github/publish.sh ci-out out >/dev/null 2>&1; true; }
cap() { local n=$1; shift; "$@" & local p=$!; ( sleep "$n"; kill -KILL $p 2>/dev/null ) >/dev/null 2>&1 & local w=$!; wait $p 2>/dev/null; local r=$?; kill $w 2>/dev/null; return $r; }
boot() { local N; N=$(last "$1"); note "boot $N"; U=$(udid "$N"); [ -n "$U" ] || { note "no $1"; return 1; }; [ -n "${LAST:-}" ] && cap 60 xcrun simctl shutdown "$LAST" 2>/dev/null; LAST=$U; cap 120 xcrun simctl boot "$U" 2>/dev/null; cap 300 xcrun simctl bootstatus "$U" -b >/dev/null 2>&1; note "booted"; cap 30 xcrun simctl status_bar "$U" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 2>/dev/null; for i in $(seq 1 ${SETTLE:-30}); do sysctl -n vm.loadavg | awk '{exit !($2 < 5)}' && break; sleep 5; done; note "installing, load $(sysctl -n vm.loadavg)"; post; cap 240 xcrun simctl install "$U" "$A" || cap 240 xcrun simctl install "$U" "$A" || { note "install failed"; return 1; }; D=$(cap 60 xcrun simctl get_app_container "$U" $ID data); [ -d "$D" ] || { note "no container"; return 1; }; mkdir -p "$D/Documents"; cp -R "$FX/library/" "$D/Documents/"; mkdir -p "$D/tmp"; cp -R "$FX/archives" "$D/tmp/"; note "ready $N $U"; post; }
run() { local more="${3:-}"; cap 30 xcrun simctl terminate "$U" $ID 2>/dev/null; cap 60 xcrun simctl launch "$U" $ID -demo "$1" -AppleLanguages "($2)" -AppleLocale "${2//-/_}" $more > /dev/null; }
crashes() { find ~/Library/Logs/DiagnosticReports -name 'Overtone*' -newer "$O/start" -exec cp {} "$O/" \; 2>/dev/null; }
shot() { run "$2" "$3" "${5:-}"; sleep "${4:-15}"; cap 40 xcrun simctl io "$U" screenshot --type=png ${DISP:+--display=$DISP} "$O/shots/$1.png" >/dev/null 2>&1 || note "shot $1 failed"; note "shot $1"; }
# opens and closes the iPhone Duo simulator; Xcode has no command for that, so this uses the open-source tool "hinge"
fold() {
  command -v hinge >/dev/null || cap 300 env HOMEBREW_NO_AUTO_UPDATE=1 brew install artemnovichkov/tap/hinge > "$O/hinge.txt" 2>&1; command -v hinge >/dev/null || { note "no hinge"; return 1; }
  case $1 in closed|land) cap 60 hinge -d "$U" close --wait; DISP=1;; half|halftall) cap 60 hinge -d "$U" half --wait; DISP=3;; *) cap 60 hinge -d "$U" open --wait; DISP=3;; esac >> "$O/hinge.txt" 2>&1
  case $1 in land|tall|halftall) cap 30 hinge -d "$U" orient landscape-left;; *) cap 30 hinge -d "$U" orient portrait;; esac >> "$O/hinge.txt" 2>&1
  { hinge -d "$U" get; hinge -d "$U" posture; hinge -d "$U" orientation; } >> "$O/hinge.txt" 2>&1; note "fold $1: $(tail -3 "$O/hinge.txt" | tr '\n' ' ')"; sleep 5
}
touch "$O/start"
# a real SMB server (Samba) and a real SSH server, both only for this machine; the user and its password exist only here
SRV=$PWD/srv; SMB=; SFTP=; export SMBARG=
servers() {
  mkdir -p "$SRV"; ssh-keygen -q -t ed25519 -N '' -f "$SRV/key" <<< y >/dev/null; ssh-keygen -q -t ed25519 -N '' -f "$SRV/host" <<< y > /dev/null; cp "$SRV/key.pub" "$SRV/allowed"; chmod 600 "$SRV"/key "$SRV"/host "$SRV"/allowed
  printf 'Port 2222\nListenAddress 127.0.0.1\nHostKey %s/host\nAuthorizedKeysFile %s/allowed\nStrictModes no\nUsePAM no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nSubsystem sftp internal-sftp\nPidFile %s/sshd.pid\n' "$SRV" "$SRV" "$SRV" > "$SRV/sshd.conf"; /usr/sbin/sshd -f "$SRV/sshd.conf" -E "$O/sshd.txt"; sleep 1
  nc -z 127.0.0.1 2222 && SFTP="-sftp 127.0.0.1:2222|$USER||${FX#/}/library|$SRV/key"
  cap 400 env HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install -q samba > "$O/brew.txt" 2>&1; local P; P=$(brew --prefix samba 2>/dev/null) || return 0; local S; S=$(ls "$P"/sbin/*smbd 2>/dev/null | head -1); [ -n "$S" ] || return 0
  printf '[global]\n server role = standalone server\n smb ports = 4455\n interfaces = lo0\n bind interfaces only = yes\n private dir = %s\n lock directory = %s\n state directory = %s\n cache directory = %s\n pid directory = %s\n log file = %s/log\n passdb backend = tdbsam:%s/pass.tdb\n disable spoolss = yes\n load printers = no\n unix extensions = no\n[Music]\n path = %s/library\n valid users = %s\n read only = yes\n' "$SRV" "$SRV" "$SRV" "$SRV" "$SRV" "$SRV" "$SRV" "$FX" "$USER" > "$SRV/smb.conf"
  printf 'tune_in\ntune_in\n' | sudo "$P/bin/smbpasswd" -c "$SRV/smb.conf" -s -a "$USER" >> "$O/brew.txt" 2>&1; sudo "$S" -F -s "$SRV/smb.conf" --no-process-group --debug-stdout > "$O/smbd.txt" 2>&1 & sleep 4; pgrep -o "$(basename "$S" | cut -c1-15)" > "$SRV/smbd.pid"
  nc -z 127.0.0.1 4455 && SMB="-smb 127.0.0.1:4455|$USER|tune_in|Music" && SMBARG="${SMB#-smb }"; note "servers: smb ${SMB:+yes} sftp ${SFTP:+yes}"
}
# what is the app doing, and is the machine still alive? One step at a time, sent off after each
look() { { echo "=== $(date -u +%T) $1 load $(sysctl -n vm.loadavg)"; top -l 2 -s 2 -n 14 -o cpu -stats pid,cpu,csw,idlew,mem,th,command 2>/dev/null | tail -15; } >> "$O/look.txt"; local p; p=$(pgrep -x Overtone | head -1); [ -n "$p" ] && cap 40 sample "$p" 2 -file "$O/sample-$1.txt" >/dev/null 2>&1; note "looked: $1"; post; }
if [[ $ST == *" probe "* ]]; then
  SETTLE=72 boot "iPhone Duo" && { cur="iPhone Duo"; DISP=1; look before; shot duo-home home zh-Hans 25; look home; run player zh-Hans; sleep 6; look playing; cap 40 xcrun simctl io "$U" screenshot --type=png --display=1 "$O/shots/duo-player.png" >/dev/null 2>&1; note "shot duo-player"; post; sleep 15; look later; cap 30 xcrun simctl terminate "$U" $ID; sleep 10; look after; }
fi
if [[ $ST == *" help "* ]]; then { xcrun simctl help; xcrun simctl help ui; xcrun simctl help io; xcrun simctl help spawn; xcrun devicectl help 2>&1 | head -40; } > "$O/simctl.txt" 2>&1; fi
if [[ $ST == *" test "* ]]; then
  pip3 install -q --break-system-packages pycryptodome > "$O/pip.txt" 2>&1; servers; CUT="date >> $SRV/cuts; pkill -f 'ssh[d].*: $USER'; sudo pkill -P $(cat "$SRV/smbd.pid" 2>/dev/null || echo 999999); echo \$? >> $SRV/cuts" python3 Tools/mockdrives.py "$FX/library" 9100 > "$O/mock.txt" 2>&1 & MOCK=$!; sleep 5; S=$(grep ^SHARE "$O/mock.txt" | cut -d' ' -f2)
  { [ -n "${cur:-}" ] || boot "iPhone 18 Pro"; } && { run selftest zh-Hans "-pretend-usb -mock 9100 -mockpass correct-horse -mockshare $S $SMB $SFTP"; note "self-test launched"; post; for i in $(seq 1 340); do sleep 3; [ $((i % 10)) = 0 ] && cp "$D/Documents/selftest.txt" "$O/" 2>/dev/null; tail -1 "$D/Documents/selftest.txt" 2>/dev/null | grep -q DONE && break; now=$(tail -1 "$D/Documents/selftest.txt" 2>/dev/null); [ -n "$now" ] && [ "$now" = "${was:-}" ] && same=$((${same:-0}+1)) || same=0; was=$now; [ $same -ge 25 ] && { note "self-test stopped after: $was"; look stalled; break; }; done; cp "$D/Documents/selftest.txt" "$O/" 2>/dev/null; cap 60 xcrun simctl spawn "$U" log show --last 8m --predicate 'process == "Overtone" AND messageType >= error' --style compact 2>/dev/null | grep -v "^Timestamp" | cut -c1-300 | sort -k5 -u | tail -60 > "$O/errors.txt"; }
fi
[ -n "${MOCK:-}" ] && { kill $MOCK 2>/dev/null; cur="${cur:-iPhone 18 Pro}"; }; note "self-test over"; cat "$SRV/cuts" >> "$O/smbd.txt" 2>/dev/null; post
if [[ $ST == *" ui "* ]]; then
  [ -n "${cur:-}" ] || { boot "iPhone 18 Pro" && cur="iPhone 18 Pro"; }; cap 30 xcrun simctl status_bar "$U" clear 2>/dev/null; [ -n "$SMBARG" ] || servers
  note "ui checks"; TEST_RUNNER_OUT="$O/shots" TEST_RUNNER_SMB="$SMBARG" cap 2100 xcodebuild test-without-building -project Overtone.xcodeproj -scheme Overtone -destination "id=$U" -derivedDataPath DD > "$O/ui.log" 2>&1; grep -E "Test Case|error:|failed|missing" "$O/ui.log" | sort -u | head -60 > "$O/ui.txt"; tail -c 4000 "$O/ui.log" >> "$O/ui.txt"; rm "$O/ui.log"; D=$(cap 60 xcrun simctl get_app_container "$U" $ID data); cp "$D/Documents/remotes.txt" "$O/" 2>/dev/null; cp "$O/shots/notes.txt" "$O/" 2>/dev/null; crashes; note "ui checks over"; post
fi
if [[ $ST == *" shots "* ]]; then
  while read -r dev name what lang look more; do
    [ -z "$dev" ] && continue; d=${dev//_/ }; pose=; [[ $d == *+* ]] && { pose=${d#*+}; d=${d%%+*}; }; if [ "$d" != "${cur:-}" ]; then boot "$d" || continue; cur=$d; DISP=; [ "$d" = "iPhone Duo" ] && { DISP=1; xcrun simctl io "$U" enumerate > "$O/duo-displays.txt" 2>&1; }; fi
    if [ -n "$pose" ] && [ "$pose" != "${posed:-}" ]; then fold "$pose" </dev/null; posed=$pose; fi
    cap 30 xcrun simctl ui "$U" appearance "${look%%:*}"; [[ $look == *:* ]] && cap 30 xcrun simctl ui "$U" content_size "${look#*:}"; shot "$name" "$what" "$lang" $([[ $name == *late ]] && echo 40 || echo 15) "${more:-}"; [[ $look == *:* ]] && cap 30 xcrun simctl ui "$U" content_size large
  done < .github/shots
fi
if [[ $ST == *" folding "* ]]; then # opens and closes the phone while the app is running: same process, same page
  boot "iPhone Duo"; DISP=1; snap() { sleep 6; cap 40 xcrun simctl io "$U" screenshot --type=png --display=$DISP "$O/shots/$1.png" >/dev/null 2>&1; note "$1, process $(pgrep -x Overtone | head -1)"; }
  cap 30 xcrun simctl ui "$U" appearance dark; fold closed </dev/null; run album zh-Hant "-playerMode art"; sleep 16; snap f1-closed; fold open </dev/null; snap f2-open; fold half </dev/null; snap f3-half; fold closed </dev/null; snap f4-closed; fold land </dev/null; snap f5-land
  fold closed </dev/null; run player zh-Hant "-playerMode art"; sleep 16; snap f6-player; fold open </dev/null; snap f7-open; fold tall </dev/null; snap f8-tall; fold open </dev/null; snap f9-open; fold closed </dev/null; snap f10-closed; fold closed </dev/null; run playerqueue zh-Hant "-playerMode art"; sleep 18; snap f12-queue; fold open </dev/null; snap f13-open; fold closed </dev/null; snap f14-closed; run player zh-Hant "-playerMode lyrics"; sleep 16; for i in 1 2 3 4 5; do hinge -d "$U" open --wait >/dev/null 2>&1; hinge -d "$U" close --wait >/dev/null 2>&1; done; fold closed </dev/null; snap f11-after-five; fold open </dev/null; snap f15-open; fold tall </dev/null; snap f16-tall; post
fi
crashes; rm "$O/start"; for f in "$O"/shots/*.png; do sips -Z 1400 "$f" >/dev/null 2>&1; done; ls "$O"
