#!/bin/bash
# Builds the app and collects everything worth looking at in out/. Stages come from .github/stages: sim, device, shots, test
set -uo pipefail
cd "$(dirname "$0")/.."; mkdir -p out; ST=" $(cat .github/stages 2>/dev/null || echo sim) "; FAIL=0
[ -f Native/out/GeneralUser-GS.sf2 ] || curl -sfL -o Native/out/GeneralUser-GS.sf2 https://github.com/mrbumpy409/GeneralUser-GS/raw/main/GeneralUser-GS.sf2 || true
# run a command for at most N seconds; macOS has no timeout(1)
limit() { local n=$1; shift; "$@" & local p=$!; ( sleep "$n"; kill -TERM $p 2>/dev/null && echo "TIMEOUT after ${n}s: $1" >> out/timeouts.txt; sleep 10; kill -KILL $p 2>/dev/null ) >/dev/null 2>&1 & local w=$!; wait $p; local r=$?; kill $w 2>/dev/null; return $r; }
post() { [ -n "${GH_TOKEN:-}" ] && .github/publish.sh ci-out out >/dev/null 2>&1; true; } # so results can be read while the rest is still running
xc() { limit 900 xcodebuild -project Overtone.xcodeproj -scheme Overtone -derivedDataPath DD CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO COMPILER_INDEX_STORE_ENABLE=NO "$@"; }
errs() { grep -E "(error|fatal):|Undefined symbol|ld: |referenced from|BUILD " "$1" | sort -u | head -150 > "$1.short"; grep -E "warning:" "$1" | grep Overtone/ | sort -u | head -60 >> "$1.short"; cat "$1.short"; }
if [[ $ST == *" sim "* ]]; then xc -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -configuration Debug build > out/sim.log 2>&1 || FAIL=1; errs out/sim.log; [ $FAIL = 1 ] && tail -c 20000 out/sim.log > out/sim.tail; rm out/sim.log; echo "$(date -u +%T) sim build fail=$FAIL" >> out/progress.txt; post; fi
if [[ $ST == *" device "* && $FAIL = 0 ]]; then
  xc -sdk iphoneos -destination 'generic/platform=iOS' -configuration Release build > out/device.log 2>&1 || FAIL=1; errs out/device.log; rm out/device.log; echo "$(date -u +%T) device build fail=$FAIL" >> out/progress.txt
  A=DD/Build/Products/Release-iphoneos/Overtone.app
  if [ $FAIL = 0 ] && [ -d $A ]; then
    rm -rf P && mkdir -p P/Payload && cp -R $A P/Payload/; strip -x P/Payload/Overtone.app/Overtone 2>/dev/null; (cd P && zip -qry -9 ../out/Overtone-1.0.0.ipa Payload)
    { plutil -p $A/Info.plist; lipo -info $A/Overtone; otool -L $A/Overtone; vtool -show-build $A/Overtone; codesign -dv $A 2>&1; ls -la $A; shasum -a 256 out/Overtone-1.0.0.ipa; } > out/ipa.txt 2>&1
  fi
fi
if [[ $ST == *" shots "* || $ST == *" test "* ]] && [ $FAIL = 0 ]; then post; limit 1500 .github/simulate.sh "$ST" > out/simulate.log 2>&1 || true; tail -40 out/simulate.log; fi
echo "fail=$FAIL" > out/result.txt; exit $FAIL
