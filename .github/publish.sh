#!/bin/bash
# usage: publish.sh <branch> <dir>  — replaces a branch of this repository with the contents of a folder
set -euo pipefail
B=$1; D=$(cd "$2" && pwd); T=$(mktemp -d); cp -R "$D"/. "$T"/; cd "$T"
git init -q -b "$B"; git config user.name ci; git config user.email ci@users.noreply.github.com
git add -A; git commit -q -m "$B from ${GITHUB_SHA:0:7}"
git push -q -f "https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git" "HEAD:$B"
