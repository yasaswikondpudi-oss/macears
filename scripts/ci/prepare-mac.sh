#!/bin/bash
# Gets one of GitHub's Macs ready for testing the app with real sound. Not for
# your own Mac: it gives permissions without asking anyone.
#
#   prepare-mac.sh devices        installs two virtual sound devices
#   prepare-mac.sh tools          builds the test tools
#   prepare-mac.sh permissions    answers macOS's privacy questions in advance
set -euo pipefail
cd "$(dirname "$0")/../.."
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "Only for GitHub's Macs." >&2; exit 1; }

case "$1" in
devices)
    # BlackHole returns whatever is played on it, so a test can tell what would have been heard.
    export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1
    brew install --cask blackhole-2ch blackhole-16ch
    sudo killall coreaudiod || true         # It finds new devices when it starts.
    ;;

tools)
    for tool in TestDAW TapProbe WindowProbe; do swift build -c release --product $tool; done
    rm -rf build/TestDAW.app
    mkdir -p build/TestDAW.app/Contents/MacOS
    cp .build/release/TestDAW build/TestDAW.app/Contents/MacOS/
    plutil -create xml1 build/TestDAW.app/Contents/Info.plist
    while read -r key value; do
        plutil -insert "$key" -string "$value" build/TestDAW.app/Contents/Info.plist
    done <<'KEYS'
CFBundleIdentifier local.samplecatcher.testdaw
CFBundleName TestDAW
CFBundleExecutable TestDAW
CFBundlePackageType APPL
CFBundleVersion 1
LSMinimumSystemVersion 14.2
NSMicrophoneUsageDescription Listens to what reached the test device.
KEYS
    codesign --force --sign - build/TestDAW.app
    ;;

permissions)
    answer() { # 2 for yes or 0 for no, permission, 0 for a bundle identifier or 1 for a path, program
        local now row database="Library/Application Support/com.apple.TCC/TCC.db"
        now=$(date +%s)
        row="INSERT OR REPLACE INTO access VALUES ('kTCCService$2', '$4', $3, $1, 4, 1, NULL, NULL, 0, 'UNUSED', NULL, 0, $now, NULL, NULL, 'UNUSED', $now);"
        sudo sqlite3 -cmd '.timeout 10000' "/$database" "$row"
        sqlite3 -cmd '.timeout 10000' "$HOME/$database" "$row"
    }
    answer "${2:-2}" AudioCapture 0 local.samplecatcher
    answer 2 Microphone 0 local.samplecatcher.testdaw
    # Command-line tools count as part of what started them, which is this program on
    # GitHub's Macs. It may already take pictures of windows and use the microphone.
    for permission in AudioCapture Accessibility PostEvent; do answer 2 $permission 1 /opt/hca/hosted-compute-agent; done
    ;;
esac
