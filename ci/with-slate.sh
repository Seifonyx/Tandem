#!/bin/sh
# Puts Slate, the owner's keyboard, into a finished Tandem .ipa: sh ci/with-slate.sh <Tandem.ipa> <new .ipa>
# Tandem without it would take the keyboard off the phone, so this fails rather than pass a plain one on.
# KEYBOARD: the keyboard's project, with build/Keyboard.appex.zip in it. PYTHON: a Python 3.
set -u
K=${KEYBOARD:-D:/Development/Projects/Keyboard}
PY=${PYTHON:-python3}
for f in "$1" "$K/tools/into_tandem.py" "$K/build/Keyboard.appex.zip"; do
    [ -f "$f" ] || { echo "no Slate in Tandem: $f is missing"; exit 1; }
done
mkdir -p "$(dirname "$2")"; rm -f "$2"
OUT=$("$PY" "$K/tools/into_tandem.py" "$1" "$K/build/Keyboard.appex.zip" "$2") || { echo "no Slate in Tandem: $OUT"; rm -f "$2"; exit 1; }
echo "$OUT"
case $OUT in *" whole, the keyboard can be started"*"= 6 App IDs"*) ;; *) echo "no Slate in Tandem: not the result it should be"; rm -f "$2"; exit 1;; esac
