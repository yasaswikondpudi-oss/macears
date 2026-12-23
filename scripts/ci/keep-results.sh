#!/bin/bash
# Puts the test results on a branch of their own, replacing the ones before.
#
#   keep-results.sh <branch>
set -euo pipefail
cd "$(dirname "$0")/../../build/results"
rm -rf .git
git init -q -b "$1"
git add -A
git -c user.name="GitHub Actions" -c user.email="actions@users.noreply.github.com" commit -qm "Results of build $GITHUB_RUN_NUMBER, $GITHUB_SHA"
git push -qf "https://x-access-token:$GH_TOKEN@github.com/$GITHUB_REPOSITORY.git" "$1"
rm -rf .git
