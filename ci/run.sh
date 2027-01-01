#!/bin/sh
# One push, start to end: decides what to test, runs ci/ci.sh, publishes a test build, and puts the result on the
# commit as a check run (its summary the "-- PASS/FAIL" lines, its text the end of the log).
#     sh ci/run.sh tests     a test/<name> branch: build and test. Check run "tests".
#     sh ci/run.sh release   main: build, test unless tested already or [quick], publish. Check run "release" (and
#                            "tests" when it tested).
# Run by the push workflow's Mac job (.github/workflows/ios.yml) or by the keeper (ci/keeper.sh), from the checked-out
# commit. Needs GH_TOKEN with checks and contents write.
set -u
KIND=$1
R=$GITHUB_REPOSITORY
SHA=$(git rev-parse HEAD)
URL="${GITHUB_SERVER_URL:-https://github.com}/$R/actions/runs/$GITHUB_RUN_ID"
TMP=${RUNNER_TEMP:-/tmp}
LOG=$TMP/run-$SHA.log
RES=build/out/results
git submodule update -q --init --recursive
export BUILD_NO=$(git rev-list --count HEAD)
VERSION=$(sh ci/version.sh)
branch=${BRANCH:-${GITHUB_REF_NAME:-$KIND}}

new_check() { # name -> id; each check run carries the run that made it (external_id), so one left open can be closed
    gh api -X POST "repos/$R/check-runs" -f name="$1" -f head_sha="$SHA" -f status=in_progress -f details_url="$URL" \
        -f external_id="$GITHUB_RUN_ID" --jq .id
}
finish_check() { # id conclusion title summary-file text-file
    gh api -X PATCH "repos/$R/check-runs/$1" -f status=completed -f conclusion="$2" -f "output[title]=$3" \
        -F "output[summary]=@$4" -F "output[text]=@$5" >/dev/null
}

TESTS=yes
why="not tested before"
if [ "$KIND" = release ]; then
    case $(git log -1 --format=%B) in *"[quick]"*) TESTS=no; why="[quick]: published first, tested on its test branch" ;; esac
    if [ $TESTS = yes ] && t=$(sh ci/tested.sh "$SHA"); then TESTS=no; why="tested already ($t)"; fi
fi
echo "$KIND at $SHA: tests $TESTS ($why)"

cid=$(new_check "$KIND") || { echo "could not make the check run"; cid=""; }
echo "$cid" > "$TMP/current-check"
t0=$(date +%s)
# each line with the time it came (UTC), so a slow part shows. 50 minutes at most, so a hang still ends with its log.
{
    perl -e 'alarm shift; exec @ARGV or exit 127' 3000 bash ci/ci.sh $TESTS 2>&1; echo $? > "$TMP/ci-status"
    pkill -f xcodebuild 2>/dev/null; pkill -f "xcrun simctl" 2>/dev/null
} | perl -MPOSIX -pe '$| = 1; print strftime("%H:%M:%S ", gmtime)' | tee "$LOG"
st=$(cat "$TMP/ci-status" 2>/dev/null || echo 1)

if [ "$st" = 0 ] && [ $TESTS = yes ] && [ "$KIND" = release ]; then tests_ok=yes; else tests_ok=no; fi
if [ "$st" = 0 ] && [ "$KIND" = release ]; then
    sh ci/publish.sh 2>&1 | tee -a "$LOG"
    grep -q "^published Tandem" "$LOG" || st=1
fi

secs=$(( $(date +%s) - t0 ))
conclusion=success; [ "$st" = 0 ] || conclusion=failure
{
    echo "$branch at $SHA: $conclusion in $secs s, tests $TESTS ($why), run $URL"
    echo
    cat "$RES/summary.txt" 2>/dev/null
    grep -E "^published Tandem|could not" "$LOG" | sed 's/^[0-9:]* //'
} | head -c 60000 > "$TMP/summary.txt"
tail -c 60000 "$LOG" > "$TMP/text.txt"
if [ "$KIND" = release ]; then title="release $VERSION ($BUILD_NO): $conclusion in $secs s"; else title="tests: $conclusion in $secs s"; fi
[ -n "$cid" ] && { finish_check "$cid" $conclusion "$title" "$TMP/summary.txt" "$TMP/text.txt" || echo "could not finish check run $cid"; }
if [ $tests_ok = yes ]; then
    t=$(new_check tests) && finish_check "$t" success "tests: success (in the release run)" "$TMP/summary.txt" "$TMP/text.txt"
fi
[ $TESTS = yes ] && [ -d build/out/shots ] && for part in apps sites; do python3 ci/pictures.py build/out/shots/$part "$R" "$SHA" || echo "could not add the pictures"; done
: > "$TMP/current-check"
echo; cat "$TMP/summary.txt"
exit "$st"
