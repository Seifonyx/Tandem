#!/bin/bash
# One build on Appcircle (free: 20 a month, 30 minutes each). Its Custom Script step, run with Bash, is this one line:
#   bash "$AC_REPOSITORY_DIR/ci/appcircle.sh"
set -u
cd "$(dirname "$0")/.."
# a build that takes too long is ended by Appcircle without its files, so it ends by itself before that
MOST=${MOST:-1500} bash ci/codemagic.sh
st=$?
cp build/out/Tandem.ipa build/out/permissions.json build/out/results.zip "${AC_OUTPUT_DIR:?}/"
exit $st
