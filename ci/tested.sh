#!/bin/sh
# Has this commit's content passed the tests already?
#     sh ci/tested.sh <sha>     prints the commit that passed and exits 0, or exits 1
# A commit passed when it carries a "tests" check run that succeeded. A commit with the same content passed too: what
# the app is built from (everything but notes and altstore.json) is the same. That's the usual
# release: a test/<name> branch tested, then rebased onto main (which CI moves on with its "AltStore source" commits)
# and pushed, so main's commit is new but its content isn't.
set -u
R=$GITHUB_REPOSITORY
sha=$1
key() { git ls-tree -r "$1" 2>/dev/null | grep -vE '\.md$|	altstore\.json$' | git hash-object --stdin; }
passed() { [ "$(gh api "repos/$R/commits/$1/check-runs?check_name=tests" --jq '[.check_runs[] | select(.conclusion == "success")] | length' 2>/dev/null)" -gt 0 ] 2>/dev/null; }

passed "$sha" && { echo "$sha"; exit 0; }
want=$(key "$sha")
git fetch -q origin '+refs/heads/test/*:refs/remotes/origin/test/*' 2>/dev/null
for c in $(git for-each-ref --format='%(objectname)' 'refs/remotes/origin/test/'); do
    [ "$c" = "$sha" ] && continue
    [ "$(key "$c")" = "$want" ] && passed "$c" && { echo "$c"; exit 0; }
done
exit 1
