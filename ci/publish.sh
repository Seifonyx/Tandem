#!/bin/sh
# Publishes a built and tested commit for the owner's iPhone: the version from WhatsNew.md gets a release of its own,
# v<version>, with Tandem.ipa and its notes, and the AltStore source (altstore.json, on main) lists it. Every build is a
# pre-release until the owner has confirmed it on the phone; then: gh release edit v<version> --prerelease=false --latest
# Run by ci/run.sh after ci/ci.sh passed, from the commit being released (BUILD_NO set by run.sh).
set -u
R=$GITHUB_REPOSITORY
SHA=$(git rev-parse HEAD)
N=${BUILD_NO:-$(git rev-list --count HEAD)}
V=$(sh ci/version.sh)
TMP=${RUNNER_TEMP:-/tmp}
IPA=build/out/Tandem.ipa
[ -f $IPA ] || { echo "nothing to publish: no .ipa"; exit 1; }
# what is offered has Slate inside, or an update would take the keyboard off the owner's phone (ci/with-slate.sh)
sh ci/with-slate.sh $IPA build/out/with-slate/Tandem.ipa || exit 1
cp "$(dirname $IPA)/permissions.json" build/out/with-slate/ || exit 1  # the keyboard asks for none of its own
IPA=build/out/with-slate/Tandem.ipa

{
    printf '## New in Tandem %s\n\n' "$V"
    python3 ci/altstore.py notes "$V"
    printf '\n\nBuild %s, %s. A test build, not confirmed on a phone yet.\n' "$N" "$SHA"
} > "$TMP/notes.md"
if gh api "repos/$R/releases/tags/v$V" >/dev/null 2>&1; then
    gh release edit "v$V" -R "$R" --notes-file "$TMP/notes.md" >/dev/null || echo "could not update the notes of v$V"
else
    gh release create "v$V" -R "$R" --prerelease --target "$SHA" --title "Tandem $V" --notes-file "$TMP/notes.md" >/dev/null ||
        { echo "could not make the release v$V"; exit 1; }
fi
gh release upload "v$V" $IPA --clobber -R "$R" >/dev/null || { echo "could not add Tandem.ipa to v$V"; exit 1; }

# the source goes to main from a worktree of its own; main may move on meanwhile, so it's tried a few times
W=$TMP/source-worktree
git worktree remove --force "$W" >/dev/null 2>&1; rm -rf "$W"
git fetch -q origin main && git worktree add -q --detach "$W" origin/main || { echo "could not check out main"; exit 1; }
done=no
for try in 1 2 3 4 5; do
    (
        cd "$W" && git fetch -q origin main && git reset -q --hard origin/main
    ) && python3 ci/altstore.py source "$N" "$V" $IPA "$W/altstore.json" > "$TMP/altstore.json" && (
        cd "$W" && cp "$TMP/altstore.json" altstore.json && git add altstore.json &&
        git -c user.name="github-actions[bot]" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
            commit -q -m "AltStore source: $V (build $N)" && git push -q origin HEAD:main
    ) && { done=yes; break; }
    sleep $((try * 3))
done
git worktree remove --force "$W" >/dev/null 2>&1
[ $done = yes ] || { echo "could not commit altstore.json to main"; exit 1; }
echo "published Tandem $V (build $N, $SHA) to v$V and the AltStore source"
