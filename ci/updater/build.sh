#!/bin/bash
# Builds Tandem's updater from SideStore's open source code (AGPL-3.0), LiveContainer's version of it, with Tandem's changes.
#     bash ci/updater/build.sh   ->  build/out/updater-<build>.zip and its SHA-256
# The zip holds SideStoreApp.framework: it is put into Tandem's .ipa, and a newer one can take its place on the phone
# (LiveContainer/Tweaks/TDUpdater.m). It isn't signed for a phone here: Tandem or AltServer does that.
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT=$PWD; OUT=$ROOT/build/out; RES=$OUT/results; WORK=$ROOT/build/updater
. ci/updater/version
rm -rf "$OUT" "$WORK"; mkdir -p "$RES" "$WORK"
step() { echo "[updater $(date -u +%H:%M:%S)] $*"; }
stop() { echo "updater checks: $* -- FAIL"; exit 1; }

step "code $CODE"
cd "$WORK"
git init -q code; cd code
git remote add origin https://github.com/LiveContainer/SideStore.git
git fetch -q --depth 1 origin "$CODE"; git checkout -q FETCH_HEAD
git submodule update -q --init --recursive --depth 1
[ "$(git rev-parse HEAD)" = "$CODE" ] || stop "another version of the code came"

step "Tandem's changes"
python3 "$ROOT/ci/updater/changes.py" . || stop "Tandem's changes don't fit this version"

step "building"
xcodebuild -version | head -1
if ! make -B build XCODEBUILD_FLAGS="-destination generic/platform=iOS -derivedDataPath $WORK/data" > "$RES/updater-build.txt" 2>&1 < /dev/null; then
    grep -E "error:" "$RES/updater-build.txt" | awk '!seen[$0]++' | cut -c1-400 | head -40
    tail -15 "$RES/updater-build.txt" | cut -c1-400
    stop "did not build"
fi

step "packing"
APP=$WORK/pack/SideStoreApp.framework
mkdir -p "$WORK/pack"
cp -R SideStore.xcarchive/Products/Applications/SideStore.app "$APP"
# its widget would need an App ID of its own, and iOS shows no widget of an app it didn't install
rm -rf "$APP/PlugIns" "$APP/_CodeSignature"
lipo -archs "$APP/SideStore"
python3 "$ROOT/ci/updater/as_library.py" "$APP/SideStore" SideStore
codesign -f -s - "$APP/SideStore"
cp "$ROOT/.github/sidelc/LCAppInfo.plist" "$APP/"
/usr/libexec/PlistBuddy -c "Add :build integer $BUILD" -c "Add :code string $CODE" "$APP/TDUpdater.plist" > /dev/null
ZIP=$OUT/updater-$BUILD.zip
(cd "$WORK/pack" && zip -qry "$ZIP" SideStoreApp.framework -x "*.DS_Store")
python3 "$ROOT/ci/updater/check.py" "$ZIP" "$BUILD"
shasum -a 256 "$ZIP" | cut -d' ' -f1 | tee "$OUT/updater-$BUILD.sha256"
step "done"
