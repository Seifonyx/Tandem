#!/bin/bash
# Builds Tandem and tests it on one Mac.
#     bash ci/ci.sh yes   the rules, the iPhone build (Tandem.ipa) and the switching itself on a simulator
#     bash ci/ci.sh sites the rules and the website app on a simulator only, to find out why a test of it fails
#     bash ci/ci.sh apps  the rules and the tests of the list of apps, twice, for a fault that comes and goes
#     bash ci/ci.sh no    the rules and the iPhone build (tested already, or [quick])
# Each check prints "<name> checks: X of Y right -- PASS" (or FAIL); those lines, and any build errors, go to
# build/out/results/summary.txt. Exits 1 if anything failed.
#
# What can't be tested here is an app really running inside Tandem: that needs an iPhone. The simulator runs Tandem's
# real switching code (MultitaskSupport/Stage) over stand-in apps that count every touch and every new layout they get.
set -u
MODE=${1:-yes}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
OUT=$ROOT/build/out
RES=$OUT/results
rm -rf "$OUT"; mkdir -p "$RES"
: > "$RES/summary.txt"
XCODEGEN_VERSION=2.49.0
BUILD_NO=${BUILD_NO:-$(git rev-list --count HEAD)}
VERSION=$(sh ci/version.sh)
failed=0

say() { echo "$*"; echo "$*" >> "$RES/summary.txt"; }
step() { echo "[ci $(date -u +%H:%M:%S)] $*" | tee -a "$RES/steps.txt"; }
limit() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@"; }
errors() { grep -E "error:|\*\* (BUILD|TEST BUILD|ARCHIVE) FAILED" "$1" | awk '!seen[$0]++' | head -${2:-25}; }
finish() {
    grep -q -- "-- FAIL" "$RES/summary.txt" && failed=1
    step "done"; echo; cat "$RES/summary.txt"; exit $failed
}

# 1. The rules: seconds, so a broken rule shows first.
step "rules"
if limit 120 swiftc -o "$RES/rules-check" LiveContainerSwiftUI/MultitaskSupport/Stage/StageLogic.swift LiveContainerSwiftUI/Updates/UpdateRules.swift LiveContainerSwiftUI/Updates/UpdaterRules.swift LiveContainerSwiftUI/Updates/PhoneLink.swift LiveContainerSwiftUI/Updates/GitHubReleases.swift LiveContainerSwiftUI/Websites/SiteRules.swift LiveContainerSwiftUI/Websites/ExtensionRules.swift LiveContainerSwiftUI/HomeScreen/HomeScreenProfile.swift LiveContainerSwiftUI/Backup/BackupFormat.swift LiveContainerSwiftUI/Backup/BackupFiles.swift LiveContainerSwiftUI/Backup/BackupFile.swift LiveContainerSwiftUI/Backup/BackupSnapshot.swift LiveContainerSwiftUI/Backup/BackupLock.swift ci/updater/TandemOffer.swift WidgetShared/WidgetRules.swift WidgetShared/OwnInstall.swift ci/tests/main.swift > "$RES/logic-build.txt" 2>&1; then
    limit 30 "$RES/rules-check" | tee "$RES/logic.txt"
    grep "checks: " "$RES/logic.txt" >> "$RES/summary.txt" || say "rules checks: no result -- FAIL"
    grep "^  wrong" "$RES/logic.txt" >> "$RES/summary.txt"
else
    say "rules checks: did not build -- FAIL"; errors "$RES/logic-build.txt" | tee -a "$RES/summary.txt"
fi
rm -f "$RES/rules-check"

# 2. Files dated by their last commit, so Xcode recompiles only what changed since the build it kept.
step "dating files"
git ls-files -z | python3 -c '
import os, subprocess, sys
files = sys.stdin.read().split("\0")[:-1]
out = subprocess.run(["git", "log", "--name-only", "--format=%ct"], capture_output=True, text=True).stdout
when, seen = 0, {}
for line in out.splitlines():
    if line.isdigit(): when = int(line)
    elif line and line not in seen: seen[line] = when
for f in files:
    if f in seen and os.path.isfile(f): os.utime(f, (seen[f], seen[f]))'

# 3. The iPhone build, the way LiveContainer makes its own .ipa.
if [ "$MODE" != sites ] && [ "$MODE" != apps ]; then
step "iPhone build"
t0=$(date +%s)
PB=/usr/libexec/PlistBuddy
# what is published is built from nothing: the keeper's folder can hold leftovers of another branch
[ "$MODE" = yes ] || rm -rf build/device
limit 1800 xcodebuild archive -project LiveContainer.xcodeproj -scheme LiveContainer -configuration Release -sdk iphoneos -arch arm64 \
    -archivePath build/Tandem.xcarchive -derivedDataPath build/device > "$RES/device-build.txt" 2>&1 < /dev/null
APP=build/Tandem.xcarchive/Products/Applications/LiveContainer.app
if [ -d "$APP" ] && ! grep -q "ARCHIVE FAILED" "$RES/device-build.txt"; then
    # the version people see, on the app and its extensions alike
    for plist in "$APP/Info.plist" "$APP"/PlugIns/*.appex/Info.plist; do
        $PB -c "Set :CFBundleShortVersionString $VERSION" "$plist"; $PB -c "Set :CFBundleVersion $VERSION" "$plist"
    done
    $PB -c "Add :TDBuild string $BUILD_NO" "$APP/Info.plist"
    # the app each added website gets a copy of, zipped so that nobody signs it before Tandem does
    step "website app"
    SITE=build/site/Payload/Website.app
    rm -rf build/site; mkdir -p "$SITE"
    if limit 300 xcrun -sdk iphoneos swiftc -swift-version 5 -O -wmo -parse-as-library -module-name Website -target arm64-apple-ios15.0 \
        -Xlinker -headerpad -Xlinker 0x2000 -o "$SITE/Website" WebsiteApp/*.swift LiveContainerSwiftUI/Websites/SiteRules.swift > "$RES/site-build.txt" 2>&1; then
        cp WebsiteApp/Info.plist "$SITE/"; $PB -c "Set :CFBundleShortVersionString $VERSION" "$SITE/Info.plist"
        # what Xcode would add itself
        $PB -c "Add :MinimumOSVersion string 15.0" -c "Add :CFBundleSupportedPlatforms array" -c "Add :CFBundleSupportedPlatforms:0 string iPhoneOS" "$SITE/Info.plist"
        codesign -f -s - "$SITE" 2>/dev/null
        (cd build/site && zip -qry "$ROOT/$APP/Website.zip" Payload -x "*.DS_Store")
        say "website app checks: 1 of 1 right -- PASS"
    else
        say "website app checks: 0 of 1 right -- FAIL (did not build)"; errors "$RES/site-build.txt" | tee -a "$RES/summary.txt"
    fi
    rm -rf build/pack; mkdir -p build/pack/Payload
    cp -R "$APP" build/pack/Payload/
    if [ -f updater.json ]; then
        python3 ci/updater/into_app.py build/pack/Payload/LiveContainer.app updater.json 2>&1 | tee "$RES/updater.txt"
        [ "${PIPESTATUS[0]}" = 0 ] || say "updater checks: $(tail -1 "$RES/updater.txt" | cut -c1-200) -- FAIL"
    else
        # like LiveContainer's own build: the part for the bundled SideStore is only in its other .ipa
        rm -rf build/pack/Payload/LiveContainer.app/Frameworks/SideStoreSupport.framework
    fi
    (cd build/pack && zip -qry "$OUT/Tandem.ipa" Payload -x "*.DS_Store")
    say "iPhone build checks: 1 of 1 right -- PASS ($VERSION build $BUILD_NO, $(( $(date +%s) - t0 )) s, $(du -h "$OUT/Tandem.ipa" | cut -f1))"
    python3 ci/check-ipa.py "$OUT/Tandem.ipa" > "$RES/ipa.txt" 2>&1; cat "$RES/ipa.txt"
    grep -E "checks: |^  wrong" "$RES/ipa.txt" >> "$RES/summary.txt" || say "ipa checks: no result -- FAIL"
else
    say "iPhone build checks: 0 of 1 right -- FAIL (did not build for iPhone)"
    e=$(errors "$RES/device-build.txt"); [ -n "$e" ] || e=$(tail -15 "$RES/device-build.txt")
    echo "$e" | tee -a "$RES/summary.txt"
fi
rm -rf build/Tandem.xcarchive build/pack
# what doesn't build isn't tried either: the free minutes are few
[ "$MODE" = yes ] && [ -f "$OUT/Tandem.ipa" ] || finish
else
    say "only the $MODE were tried: nothing here may be published"
fi

# 4. The switching on a simulator: Tandem's own code, moved by real drags and taps.
step "harness project"
XG=$HOME/.cache/xcodegen-$XCODEGEN_VERSION/xcodegen/bin/xcodegen
if [ ! -x "$XG" ]; then
    mkdir -p "$HOME/.cache/xcodegen-$XCODEGEN_VERSION"
    curl -fsSL -o "$HOME/.cache/xcodegen.zip" "https://github.com/yonaskolb/XcodeGen/releases/download/$XCODEGEN_VERSION/xcodegen.zip" &&
        unzip -qo "$HOME/.cache/xcodegen.zip" -d "$HOME/.cache/xcodegen-$XCODEGEN_VERSION" && rm -f "$HOME/.cache/xcodegen.zip"
fi
(cd ci/harness && "$XG" generate --quiet) || { say "harness checks: XcodeGen failed -- FAIL"; finish; }
step "harness build"
limit 900 xcodebuild -project ci/harness/StageHarness.xcodeproj -scheme StageHarness -sdk iphonesimulator \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath build/sim CODE_SIGNING_ALLOWED=NO \
    build-for-testing > "$RES/sim-build.txt" 2>&1 < /dev/null || {
        say "switching on a simulator checks: did not build -- FAIL"; errors "$RES/sim-build.txt" | tee -a "$RES/summary.txt"; finish; }

step "simulators"
# the website app has one of its own, so its tests run beside the others
PAIR=$(limit 60 xcrun simctl list -j devices available | python3 -c '
import json, re, subprocess, sys
found = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not m: continue
    for d in devices:
        if d["name"].startswith("iPhone"):
            found.append(((int(m[1]), int(m[2])), "Pro" in d["name"] and "Max" not in d["name"], d["udid"], d["deviceTypeIdentifier"], runtime))
if found:
    best = max(found)
    print(best[2], subprocess.run(["xcrun", "simctl", "create", "Tandem websites", best[3], best[4]], capture_output=True, text=True).stdout.strip())')
SIM=${PAIR%% *} SIM2=${PAIR#* }
[ -n "$SIM" ] && [ -n "$SIM2" ] && [ "$SIM" != "$SIM2" ] || { say "simulator checks: no iPhone on this Mac -- FAIL"; finish; }
ready() { limit 180 xcrun simctl boot "$1" 2>/dev/null; limit 420 xcrun simctl bootstatus "$1" -b | tail -1; }
[ "$MODE" = sites ] || ready "$SIM" &
[ "$MODE" = apps ] || ready "$SIM2" &
# the website the website app opens, with a short film in pieces, as sites send it
{ [ "$MODE" = apps ] || limit 120 xcrun swift ci/harness/film.swift ci/harness/Site/film.mp4 > "$RES/film.txt" 2>&1 || say "film checks: 0 of 1 right -- FAIL ($(tail -1 "$RES/film.txt" | cut -c1-200))"; } &
# the two extensions Tandem suggests and the real list of ads, for the test that opens a website with them
{ [ "$MODE" = apps ] || sh ci/harness/extensions.sh build/extensions > "$RES/extensions.txt" 2>&1 || say "  the real extensions could not be downloaded, so they were not tried"; } &
wait
# a simulator kept by the keeper would run the last push's tests again
limit 30 xcrun simctl uninstall "$SIM" io.github.seifonyx.stageharness.uitests.xctrunner 2>/dev/null
limit 30 xcrun simctl uninstall "$SIM" io.github.seifonyx.stageharness 2>/dev/null
[ "$MODE" = apps ] || limit 60 xcrun simctl install "$SIM2" "$(ls -d build/sim/Build/Products/*-iphonesimulator/Website.app | head -1)"
python3 -m http.server 8765 --directory ci/harness/Site > "$RES/site-server.txt" 2>&1 &
SERVER=$!
trap 'kill $SERVER 2>/dev/null; xcrun simctl delete "$SIM2" 2>/dev/null' EXIT

step "switching on a simulator"
# one part of the tests on one simulator: its name, the simulator, which tests
part() {
    local name=$1 sim=$2; shift 2
    limit 1200 xcodebuild test-without-building "$@" -xctestrun "$(ls build/sim/Build/Products/*.xctestrun | head -1)" -destination "id=$sim" \
        -resultBundlePath "$RES/$name.xcresult" -parallel-testing-enabled NO -test-timeouts-enabled YES \
        -default-test-execution-time-allowance 180 -maximum-test-execution-time-allowance 300 \
        -collect-test-diagnostics never > "$RES/$name-log.txt" 2>&1 < /dev/null
    # the pictures the tests took
    limit 60 xcrun xcresulttool export attachments --path "$RES/$name.xcresult" --output-path "$OUT/shots/$name" >/dev/null 2>&1
    rm -rf "$RES/$name.xcresult"
}
rm -rf "$RES"/*.xcresult; mkdir -p "$OUT/shots"
SITES=StageHarnessUITests/WebsiteTests
case "$MODE" in
    sites) parts=1; part sites "$SIM2" "-only-testing:$SITES" ;;
    apps) parts=1; part apps "$SIM" -only-testing:StageHarnessUITests/AppListTests -test-iterations 2 ;;
    *) parts=2; part sites "$SIM2" "-only-testing:$SITES" & other=$!; part apps "$SIM" "-skip-testing:$SITES"; wait $other ;;
esac
cat "$RES"/apps-log.txt "$RES"/sites-log.txt > "$RES/uitest-log.txt" 2>/dev/null
passed=$(grep -cE "^Test Case .* passed" "$RES/uitest-log.txt")
wrong=$(grep -cE "^Test Case .* failed" "$RES/uitest-log.txt")
if [ "$passed" -gt 0 ] && [ "$wrong" = 0 ] && [ "$(grep -c "TEST EXECUTE SUCCEEDED" "$RES/uitest-log.txt")" = $parts ]; then verdict=PASS; else verdict=FAIL; fi
say "switching on a simulator checks: $passed of $((passed + wrong)) right -- $verdict"
grep -E "^Test Case .* (passed|failed)" "$RES/uitest-log.txt" | sed -E "s/^Test Case '-\[[A-Za-z]+\.?[A-Za-z]* ([A-Za-z0-9_]+)\]' /  \1 /" >> "$RES/summary.txt"
grep -E "error: " "$RES/uitest-log.txt" | awk '!seen[$0]++' | cut -c1-400 | head -30 >> "$RES/summary.txt"
# what the website app wrote down itself
cp "$(xcrun simctl get_app_container "$SIM2" io.github.seifonyx.tandem.site data)/Library/Application Support/TandemWebsite/log.txt" "$RES/website-log.txt" 2>/dev/null
grep -E "last picture|extensions: |back after|advertisement|clear sheet|came to no click" "$RES/website-log.txt" | tail -12
if [ $verdict != PASS ] && [ "$MODE" != apps ]; then
    tail -25 "$RES/uitest-log.txt"
    echo "--- the website app's log"; grep -E "extension|ad blocker" "$RES/website-log.txt" | cut -c1-900 | tail -40
fi
if [ "$MODE" = apps ]; then
    grep "^apps: " "$RES/uitest-log.txt" | tail -4
    # one picture in the log itself, where it can be read without fetching a file
    python3 - "$OUT/shots/apps" <<'PY'
import base64, json, os, subprocess, sys
folder = sys.argv[1]
try: tests = json.load(open(os.path.join(folder, "manifest.json"), encoding="utf-8"))
except (OSError, ValueError): sys.exit("no pictures")
all = [a for t in tests for a in t.get("attachments", []) if a.get("exportedFileName", "").lower().endswith((".png", ".jpg", ".jpeg", ".heic"))]
wrong = [a for a in all if a.get("isAssociatedWithFailure") or "without More" in a.get("suggestedHumanReadableName", "")]
for a in (wrong or all)[:2]:
    subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "40", "-Z", "700", os.path.join(folder, a["exportedFileName"]), "--out", "/tmp/one.jpg"], capture_output=True, timeout=30)
    print("PICTURE", a.get("suggestedHumanReadableName", "?").replace(" ", "_"), base64.b64encode(open("/tmp/one.jpg", "rb").read()).decode())
PY
fi
finish
