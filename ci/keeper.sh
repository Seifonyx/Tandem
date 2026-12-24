#!/bin/sh
# The keeper: a Mac kept for this repository, so a push is built and tested at once instead of waiting 5 to 15 minutes
# for GitHub to hand out a Mac. Run by .github/workflows/keeper.yml, from a copy in $RUNNER_TEMP (checking out another
# commit must not change the script while sh reads it).
#
# Every 10 s it looks at the heads of main and test/*. The push workflow's own run (ios.yml) asks first whether a keeper
# is in its loop, and if so leaves its Mac job out ("ci" skipped); such a push is the keeper's. It checks the commit out
# and runs that commit's own ci/run.sh:
#   test/<name>  built and tested: check run "tests"
#   main         built, tested unless tested already or [quick], published as a test build: check run "release"
# The simulator, XcodeGen and Xcode's build folders stay between pushes, so a run is the incremental build and the tests.
#
# A job lasts 6 hours at most. At RELAY_AT the keeper starts the next one and stops taking pushes once that one is in its
# loop (or at STOP_AT); what it is doing then it finishes. After IDLE seconds with no push it ends (the next push starts
# another), and says so (ended=idle), so keeper.yml doesn't start a new one.
set -u
R=$GITHUB_REPOSITORY
ME=$GITHUB_RUN_ID
URL="$GITHUB_SERVER_URL/$R/actions/runs/$ME"
RELAY_AT=${RELAY_AT:-17400}   # 290 min
STOP_AT=${STOP_AT:-19200}     # 320 min
RELAY_WAIT=${RELAY_WAIT:-240} # how long the next keeper may wait for a Mac before this one lets go of its own
IDLE=${IDLE:-2700}            # 45 min without a push
SCRIPTS=${SCRIPTS:-main}
BEGAN=$(date +%s)
SEEN="$RUNNER_TEMP/keeper-seen";  : > "$SEEN"
OURS="$RUNNER_TEMP/keeper-ours";  : > "$OURS"
relayed=no relay_after=0 relay_waiting_since=0
last_heads="" hot_until=0 last_scan=0 last_relay_look=0
last_work=0   # seconds in, of the last push seen or worked on
ended=relay

say() { echo "[keeper $(date -u +%H:%M:%S)] $*"; }
elapsed() { echo $(( $(date +%s) - BEGAN )); }
limit() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@"; }

# The keepers started since the relay: "loop" when one's Mac job is in progress, "waiting" when one is yet to get a Mac,
# "gone" when every one has ended without a loop, "none" before any shows up.
successor_state() {
    state=none
    gh api "repos/$R/actions/workflows/keeper.yml/runs?per_page=10" \
        --jq ".workflow_runs[] | select(.id > $relay_after) | \"\\(.id) \\(.status)\"" > "$RUNNER_TEMP/keeper-next" 2>/dev/null || { echo unknown; return; }
    while read -r n_id n_status; do
        job=$(gh api "repos/$R/actions/runs/$n_id/jobs" --jq '[.jobs[] | select(.name=="keeper") | .status] | first // "none"' 2>/dev/null) || { echo unknown; return; }
        case $job in
            in_progress) echo loop; return ;;
            queued|waiting|pending) state=waiting ;;
            none) if [ "$n_status" = completed ]; then [ $state = none ] && state=gone; else state=waiting; fi ;;
            *) [ $state = none ] && state=gone ;;
        esac
    done < "$RUNNER_TEMP/keeper-next"
    echo $state
}

start_relay() {
    relay_after=$(gh api "repos/$R/actions/workflows/keeper.yml/runs?per_page=1" --jq '.workflow_runs[0].id // 0' 2>/dev/null)
    [ -n "$relay_after" ] || return 1
    relay_waiting_since=0
    gh workflow run keeper.yml -R "$R" --ref main -f relay=yes -f scripts="$SCRIPTS"
}

abandon_check() { # id why
    gh api -X PATCH "repos/$R/check-runs/$1" -f status=completed -f conclusion=cancelled -f "output[title]=$2" \
        -f "output[summary]=$2" >/dev/null 2>&1
}

# A push already taken: a check run of that name done, or in progress under a run still going. One left in progress by
# a run that stopped (cancelled, or out of time mid-push) is closed as abandoned and the push is taken again.
taken() { # sha name
    gh api "repos/$R/commits/$1/check-runs?check_name=$2" --jq '.check_runs[] | "\(.id) \(.status) \(.external_id // "-")"' \
        > "$RUNNER_TEMP/keeper-checks" 2>/dev/null || return 0
    while read -r c_id c_status c_owner; do
        [ "$c_status" = completed ] && return 0
        [ "$c_owner" = "$ME" ] && return 0
        owner=$(gh api "repos/$R/actions/runs/$c_owner" --jq .status 2>/dev/null)
        [ "$owner" = in_progress ] && return 0
        say "check run $c_id on $1 left in progress by run $c_owner ($owner), abandoned"
        abandon_check "$c_id" "abandoned: run $c_owner stopped before finishing"
    done < "$RUNNER_TEMP/keeper-checks"
    return 1
}

# Stopped (cancelled, or the job's time is up): the check run being worked on is closed as cancelled, not left open.
on_stop() {
    c=$(cat "$RUNNER_TEMP/current-check" 2>/dev/null)
    [ -n "$c" ] && abandon_check "$c" "cancelled: keeper run $ME was stopped"
    say "stopped"
    exit 1
}
trap on_stop INT TERM

kind_of() { case $1 in main) echo release ;; test/*) echo tests ;; *) echo none ;; esac; }

process() { # sha branch
    sha=$1 branch=$2
    case $branch in
        main) kind=release ;;
        test/*) kind=tests ;;
        *) return 1 ;;
    esac
    taken "$sha" "$kind" && return 1
    say "$branch $sha: $kind"
    # untracked files another branch left are cleaned away; Xcode's build folders (ignored) stay
    if ! { git fetch -q origin "$sha" main && git checkout -qf --detach "$sha" && git clean -qfd; }; then
        say "could not check out $sha"; return 1
    fi
    [ -f ci/run.sh ] || { say "$sha has no ci/run.sh: left alone"; return 1; }
    echo "::group::$branch $sha ($kind)"
    t0=$(date +%s)
    BRANCH=$branch sh ci/run.sh "$kind" < /dev/null
    st=$?
    echo "::endgroup::"
    say "$branch $sha: $( [ $st = 0 ] && echo success || echo failure ) in $(( $(date +%s) - t0 )) s"
    return 0
}

# Pushes that are the keeper's: the workflow's run of a branch's current head, done, with its Mac job left out.
scan() {
    heads=$1
    gh api "repos/$R/actions/workflows/ios.yml/runs?per_page=15" \
        --jq '.workflow_runs[] | select(.status == "completed" and (now - (.created_at | fromdateiso8601)) < 21600) | "\(.id) \(.head_sha) \(.head_branch)"' 2>/dev/null |
    while read -r id sha branch; do
        grep -qx "$id" "$SEEN" && continue
        printf '%s\n' "$heads" | awk -v s="$sha" -v r="refs/heads/$branch" '$1 == s && $2 == r { f = 1 } END { exit !f }' || continue
        # the keepers' pushes are looked at again on each scan (taken() decides); the workflow's own are not
        if grep -qx "$id" "$OURS"; then echo "$sha $branch"; continue; fi
        n=$(gh api "repos/$R/actions/runs/$id/jobs" --jq '[.jobs[] | select(.name=="ci" and .conclusion=="skipped")] | length' 2>/dev/null) || continue
        if [ "${n:-0}" -gt 0 ]; then echo "$id" >> "$OURS"; echo "$sha $branch"; else echo "$id" >> "$SEEN"; fi
    done
}

say "in the loop, run $URL"
while :; do
    e=$(elapsed)
    if [ $relayed = no ] && [ "$e" -ge "$RELAY_AT" ]; then
        if start_relay; then relayed=yes; last_relay_look=$e; say "started the next keeper (after run $relay_after)"; fi
    fi
    if [ "$e" -ge "$STOP_AT" ]; then say "time is up, handing over"; break; fi
    if [ $relayed = no ] && [ $((e - last_work)) -ge "$IDLE" ]; then say "no push for $((e - last_work)) s: ending (the next push starts a keeper)"; ended=idle; break; fi
    if [ $relayed = yes ] && [ $((e - last_relay_look)) -ge 60 ]; then
        last_relay_look=$e
        case $(successor_state) in
            loop) say "the next keeper is in its loop, handing over"; break ;;
            waiting)
                [ "$relay_waiting_since" = 0 ] && relay_waiting_since=$e
                if [ $((e - relay_waiting_since)) -ge "$RELAY_WAIT" ]; then
                    say "the next keeper has waited $((e - relay_waiting_since)) s for a Mac: letting go of this one for it"; break
                fi ;;
            gone) say "the next keeper ended without getting a Mac: starting another"; relayed=no ;;
        esac
    fi
    heads=$(git ls-remote origin 'refs/heads/main' 'refs/heads/test/*' 2>/dev/null)
    if [ -n "$heads" ] && [ "$heads" != "$last_heads" ]; then
        [ -n "$last_heads" ] && last_work=$e
        last_heads=$heads
        hot_until=$((e + 240))
    fi
    # just after a push its run takes a moment to finish: looked for every round for 4 minutes, else every 2
    if [ -n "$last_heads" ] && { [ "$e" -lt "$hot_until" ] || [ $((e - last_scan)) -ge 120 ]; }; then
        last_scan=$e
        work=$(scan "$last_heads")
        if [ -n "$work" ]; then
            # a release before any tests, and one push at a time with a fresh look after each
            { printf '%s\n' "$work" | awk '$2 == "main"'; printf '%s\n' "$work" | awk '$2 != "main"'; } > "$RUNNER_TEMP/keeper-work"
            did=no
            while read -r w_sha w_branch; do
                if process "$w_sha" "$w_branch" < /dev/null; then did=yes; break; fi
            done < "$RUNNER_TEMP/keeper-work"
            if [ $did = yes ]; then last_work=$(elapsed); continue; fi
        fi
    fi
    sleep 10
done
echo "ended=$ended" >> "${GITHUB_OUTPUT:-/dev/null}"
