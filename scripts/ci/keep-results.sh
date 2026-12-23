#!/bin/bash
# Puts the test results on the branch "test-results", replacing the ones before.
set -euo pipefail
cd "$(dirname "$0")/../../build/results"
rm -rf .git
git init -q -b test-results
git add -A
git -c user.name="GitHub Actions" -c user.email="actions@users.noreply.github.com" commit -qm "Results of build $GITHUB_RUN_NUMBER, $GITHUB_SHA"
git push -qf "https://x-access-token:$GITHUB_TOKEN@github.com/$GITHUB_REPOSITORY.git" test-results
rm -rf .git
