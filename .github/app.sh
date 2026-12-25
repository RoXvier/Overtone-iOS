#!/bin/bash
# Builds the app and collects everything worth looking at in out/. Stages come from .github/stages: sim, device, shots, test
set -uo pipefail
cd "$(dirname "$0")/.."; mkdir -p out; ST=" $(cat .github/stages 2>/dev/null || echo sim) "; FAIL=0
[ -f Native/out/GeneralUser-GS.sf2 ] || curl -sfL -o Native/out/GeneralUser-GS.sf2 https://github.com/mrbumpy409/GeneralUser-GS/raw/main/GeneralUser-GS.sf2 || true
# run a command for at most N seconds; macOS has no timeout(1)
limit() { local n=$1; shift; "$@" & local p=$!; ( sleep "$n"; kill -TERM $p 2>/dev/null && echo "TIMEOUT after ${n}s: $1" >> out/timeouts.txt; sleep 10; kill -KILL $p 2>/dev/null ) >/dev/null 2>&1 & local w=$!; wait $p; local r=$?; kill $w 2>/dev/null; return $r; }
post() { [ -n "${GH_TOKEN:-}" ] && .github/publish.sh ci-out out >/dev/null 2>&1; true; } # so results can be read while the rest is still running
OLD=; [ "$(xcrun --sdk iphonesimulator --show-sdk-version | cut -d. -f1)" -lt 27 ] && OLD=' -D OLD_SDK' # last year's Xcode can still build and test everything but the fold layout
xc() { limit 600 xcodebuild -project Overtone.xcodeproj -scheme Overtone -derivedDataPath DD COMPILER_INDEX_STORE_ENABLE=NO -IDEBuildingContinueBuildingAfterErrors=YES OTHER_SWIFT_FLAGS='$(inherited) -Xfrontend -solver-expression-time-threshold=20 -Xfrontend -warn-long-expression-type-checking=1500'"$OLD" "$@"; }
errs() { grep -E "(error|fatal):|Undefined symbol|ld: |referenced from|BUILD " "$1" | sort -u | head -150 > "$1.short"; grep -E "warning:" "$1" | grep -E "(Overtone|Shared|Widgets|Checks)/" | sort -u | head -60 >> "$1.short"; cat "$1.short"; }
( while sleep 12; do { echo "== $(date -u +%T) load $(sysctl -n vm.loadavg) free $(df -m / | awk 'NR==2{print $4}') MB $(memory_pressure -Q 2>/dev/null | tail -1 | grep -oE '[0-9]+%')"; top -l 2 -s 1 -n 7 -o cpu -stats pid,cpu,mem,th,state,command 2>/dev/null | tail -7; } >> out/ps.txt; n=$((${n:-0}+1)); [ $((n % 3)) = 0 ] && { tail -c 6000 out/sim.log > out/sim.now 2>/dev/null; post & }; done ) >/dev/null 2>&1 & WATCH=$!
echo "$(date -u +%T) start $(xcodebuild -version | tr '\n' ' ') macOS $(sw_vers -productVersion)" >> out/progress.txt; { xcrun simctl list devices available; df -h /; sysctl hw.memsize hw.ncpu; } > out/devices.txt 2>&1; post
if [[ $ST == *" sim "* ]]; then xc CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO AD_HOC_CODE_SIGNING_ALLOWED=YES -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -configuration Debug build-for-testing > out/sim.log 2>&1 || FAIL=1; errs out/sim.log; [ $FAIL = 1 ] && tail -c 20000 out/sim.log > out/sim.tail; rm out/sim.log; echo "$(date -u +%T) sim build fail=$FAIL" >> out/progress.txt; post; fi
if [[ $ST == *" device "* && $FAIL = 0 ]]; then
  xc CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO -sdk iphoneos -destination 'generic/platform=iOS' -configuration Release build > out/device.log 2>&1 || FAIL=1; errs out/device.log; rm out/device.log; echo "$(date -u +%T) device build fail=$FAIL" >> out/progress.txt
  A=DD/Build/Products/Release-iphoneos/Overtone.app
  if [ $FAIL = 0 ] && [ -d $A ]; then
    rm -rf P && mkdir -p P/Payload && cp -R $A P/Payload/; B=P/Payload/Overtone.app; V=$(plutil -extract CFBundleShortVersionString raw $A/Info.plist); W=$B/PlugIns/OvertoneWidgets.appex; strip -x $B/Overtone $W/OvertoneWidgets 2>/dev/null
    # no certificate, but the signature says which shared folder the app and its widgets want, so signing tools set one up
    codesign -f -s - --entitlements Shared.entitlements --generate-entitlement-der $W; codesign -f -s - --entitlements Shared.entitlements --generate-entitlement-der $B
    (cd P && mkdir -p ../ipa && zip -qry -9 "../ipa/Overtone-$V.ipa" Payload)
    { plutil -p $A/Info.plist; lipo -info $A/Overtone; otool -L $A/Overtone; vtool -show-build $A/Overtone; codesign -dv --entitlements - $B 2>&1; codesign -dv --entitlements - $W 2>&1; codesign --verify --deep --strict --verbose=2 $B 2>&1; ls -la $B $W; plutil -p $W/Info.plist; shasum -a 256 ipa/*; } > out/ipa.txt 2>&1
    [ -n "${GH_TOKEN:-}" ] && { .github/publish.sh ci-ipa ipa || .github/publish.sh ci-ipa ipa; echo "$(date -u +%T) ipa sent $?" >> out/progress.txt; }
  fi
fi
if [[ $ST == *" shots "* || $ST == *" test "* || $ST == *" probe "* || $ST == *" ui "* || $ST == *" folding "* ]] && [ $FAIL = 0 ]; then post; limit 4500 .github/simulate.sh "$ST" > out/simulate.log 2>&1 || true; tail -40 out/simulate.log; fi
kill $WATCH 2>/dev/null; rm -f out/sim.now; echo "fail=$FAIL" > out/result.txt; exit $FAIL
