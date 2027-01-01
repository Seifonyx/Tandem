#!/bin/bash
# One build on Codemagic (codemagic.yaml), Bitrise (bitrise.yml), CircleCI or Appcircle (ci/appcircle.sh): ci/ci.sh with nothing sent to GitHub, so it needs no token.
# Its log ends with the "-- PASS/FAIL" lines; results.zip has the logs and the tests' pictures.
set -u
cd "$(dirname "$0")/.."
[ "$(git rev-parse --is-shallow-repository)" = false ] || git fetch -q --unshallow origin || { echo "could not fetch the whole history"; exit 1; }
git submodule update -q --init --recursive || { echo "could not fetch the submodules"; exit 1; }
export BUILD_NO=$(git rev-list --count HEAD)
echo "Tandem $(sh ci/version.sh) build $BUILD_NO at $(git rev-parse HEAD)"
# "[sites]" in the last commit's message: the website app only, which takes a third of the minutes. "[try SwitchingTests/testFlickIsEnough 10]": that test, 10 times
case "$(git log -1 --format=%s)" in *"[sites]"*) MODE=sites ;; *"[try "*) MODE=some; set -- $(git log -1 --format=%s | sed 's/.*\[try \([^]]*\)\].*/\1/'); export ONLY=$1 TIMES=${2:-1} ;; *) MODE=yes ;; esac
xcodebuild -version; sw_vers -productVersion; sysctl -n hw.ncpu hw.memsize

# each line with its time (UTC). 40 minutes at most, so a hang still ends with its log and leaves free minutes.
perl -e 'alarm shift; exec @ARGV or exit 127' "${MOST:-2400}" bash ci/ci.sh "$MODE" 2>&1 | perl -MPOSIX -pe '$| = 1; print strftime("%H:%M:%S ", gmtime)'
st=${PIPESTATUS[0]}
du -sh build/device build/sim 2>/dev/null
mkdir -p build/out/results
(cd build/out && rm -f results.zip && zip -qr results.zip results $([ -d shots ] && echo shots))
echo "commit $(git rev-parse HEAD), exit $st"
exit "$st"
