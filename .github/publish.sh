#!/bin/bash
# usage: publish.sh <branch> <dir>  — replaces a branch of this repository with the contents of a folder
set -uo pipefail
B=$1; D=$(cd "$2" && pwd); T=$(mktemp -d); cp -R "$D"/. "$T"/ && cd "$T" || exit 1
git init -q -b "$B"; git config user.name ci; git config user.email ci@users.noreply.github.com
git add -A && git commit -q -m "$B from ${GITHUB_SHA:0:7}" || exit 1
# a push that stalls gives up by itself instead of holding up the build
git -c http.lowSpeedLimit=2000 -c http.lowSpeedTime=20 push -q -f "https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git" "HEAD:$B" & P=$!
( sleep 90; kill $P 2>/dev/null ) >/dev/null 2>&1 & W=$!
wait $P; R=$?; kill $W 2>/dev/null || true; exit $R
