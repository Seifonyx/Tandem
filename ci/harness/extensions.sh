#!/bin/sh
# Downloads Dark Reader, uBlock Origin Lite and EasyList into a folder, the way Tandem keeps them for a website.
# Usage: ci/harness/extensions.sh <folder>
set -e
rm -rf "$1"; mkdir -p "$1"; cd "$1"
get() { curl -fsSL --retry 3 -m 90 -o "$2" "$1"; }
newest() { # project, a word in the file's name
    get "https://api.github.com/repos/$1/releases/latest" release.json
    python3 -c 'import json, sys; print([a["browser_download_url"] for a in json.load(open("release.json"))["assets"] if sys.argv[1] in a["name"]][0])' "$2"
}
get "$(newest darkreader/darkreader chrome-mv3)" dark.zip
get "$(newest uBlockOrigin/uBOL-home safari)" ubol.zip
unzip -q dark.zip -d github-darkreader-darkreader
unzip -q ubol.zip -d github-ublockorigin-ubol-home
get https://easylist-downloads.adblockplus.org/easylist_content_blocker.json ads.json
rm -f dark.zip ubol.zip release.json
ls -l
