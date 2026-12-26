#!/bin/sh
# Downloads Dark Reader, uBlock Origin Lite and EasyList into a folder, the way Tandem keeps them for a website.
# Usage: ci/harness/extensions.sh <folder>
set -e
rm -rf "$1"; mkdir -p "$1"; cd "$1"
get() { curl -fsSL --retry 3 -m 90 -o "$2" "$1"; }
# without GitHub's interface for programs: that one refuses a Mac many people share
newest() { curl -fsSL --retry 3 -m 60 -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest" | sed 's|.*/tag/||'; }
get "https://github.com/darkreader/darkreader/releases/download/$(newest darkreader/darkreader)/darkreader-chrome-mv3.zip" dark.zip
tag=$(newest uBlockOrigin/uBOL-home)
get "https://github.com/uBlockOrigin/uBOL-home/releases/download/$tag/uBOLite_$tag.safari.zip" ubol.zip
unzip -q dark.zip -d github-darkreader-darkreader
unzip -q ubol.zip -d github-ublockorigin-ubol-home
get https://easylist-downloads.adblockplus.org/easylist_content_blocker.json ads.json
rm -f dark.zip ubol.zip
ls -l
