#!/bin/sh
# The version this commit ships as (like 4.0.0.1): the top heading of WhatsNew.md.
#     V=$(sh ci/version.sh)
v=$(sed -n 's/^## *\([0-9][0-9.]*[0-9]\).*/\1/p' WhatsNew.md 2>/dev/null | head -1)
echo "${v:-4.0.0}"
