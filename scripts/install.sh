#!/bin/bash
# Builds MacEars on this Mac, puts it into the Applications folder and opens it.
# Needs Apple's command line tools: xcode-select --install
set -uo pipefail
cd "$(dirname "$0")/.."
target=${TARGET:-/Applications/MacEars.app}
mkdir -p build

if ! xcrun --find swift > /dev/null 2>&1; then
    echo "Apple's command line tools are missing. Run this first, and click Install:  xcode-select --install"
    exit 1
fi
if [ -e "$target" ] && ! grep -q "local.macears" "$target/Contents/Info.plist"; then
    echo "There is already a different app called MacEars in your Applications folder. Rename it first."
    exit 1
fi

echo "Building MacEars. This takes a few minutes the first time…"
if ! scripts/build-app.sh > build/build.log 2>&1; then
    {
        sw_vers
        xcrun swift --version 2>&1 | head -2
        grep -E "error:" build/build.log | sort -u | head -60 || tail -40 build/build.log
    } | sed "s#$PWD/##g" > build/problem.txt
    pbcopy < build/problem.txt
    echo "That didn't work yet. The reason is already copied: paste it into the chat with Claude."
    exit 1
fi

pkill -x MacEars && sleep 1
rm -rf "$target"
ditto build/MacEars.app "$target" || exit 1
# Every build has a signature of its own, so the permission macOS gave to the one before
# doesn't count for this one. Forgetting it makes macOS ask again.
tccutil reset AudioCapture local.macears > /dev/null 2>&1
open "$target"
echo "MacEars is in your Applications folder and should be open now."
echo "When you click Start, your Mac asks for permission. Click Allow."
