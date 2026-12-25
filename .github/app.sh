#!/bin/bash
# Builds the app and collects everything worth looking at in out/. Stages come from .github/stages: sim, device, shots, test
set -uo pipefail
cd "$(dirname "$0")/.."; mkdir -p out; ST=" $(cat .github/stages 2>/dev/null || echo sim) "; FAIL=0
[ -f Native/out/GeneralUser-GS.sf2 ] || curl -sfL -o Native/out/GeneralUser-GS.sf2 https://github.com/mrbumpy409/GeneralUser-GS/raw/main/GeneralUser-GS.sf2 || true
xc() { xcodebuild -project Overtone.xcodeproj -scheme Overtone -derivedDataPath DD CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO COMPILER_INDEX_STORE_ENABLE=NO "$@"; }
errs() { grep -E "(error|fatal):|Undefined symbol|ld: |referenced from|BUILD " "$1" | sort -u | head -150 > "$1.short"; grep -E "warning:" "$1" | grep Overtone/ | sort -u | head -60 >> "$1.short"; cat "$1.short"; }
if [[ $ST == *" sim "* ]]; then xc -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -configuration Debug build > out/sim.log 2>&1 || FAIL=1; errs out/sim.log; rm out/sim.log; fi
if [[ $ST == *" device "* && $FAIL = 0 ]]; then
  xc -sdk iphoneos -destination 'generic/platform=iOS' -configuration Release build > out/device.log 2>&1 || FAIL=1; errs out/device.log; rm out/device.log
  A=DD/Build/Products/Release-iphoneos/Overtone.app
  if [ $FAIL = 0 ] && [ -d $A ]; then
    rm -rf P && mkdir -p P/Payload && cp -R $A P/Payload/; strip -x P/Payload/Overtone.app/Overtone 2>/dev/null; (cd P && zip -qry -9 ../out/Overtone-1.0.0.ipa Payload)
    { plutil -p $A/Info.plist; lipo -info $A/Overtone; otool -L $A/Overtone; vtool -show-build $A/Overtone; codesign -dv $A 2>&1; ls -la $A; shasum -a 256 out/Overtone-1.0.0.ipa; } > out/ipa.txt 2>&1
  fi
fi
if [[ $ST == *" shots "* || $ST == *" test "* ]] && [ $FAIL = 0 ]; then .github/simulate.sh "$ST" > out/simulate.log 2>&1 || true; tail -40 out/simulate.log; fi
echo "fail=$FAIL" > out/result.txt; exit $FAIL
