#!/bin/bash
# Builds "build/Sample Catcher.app" for Apple silicon and Intel Macs, and a ZIP of it.
#
#   scripts/build-app.sh [version]
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1:-1.0.0}
app="build/Sample Catcher.app"

for arch in arm64 x86_64; do
    swift build -c release --arch $arch --product SampleCatcher
done

rm -rf "$app" build/SampleCatcher.zip
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create -output "$app/Contents/MacOS/SampleCatcher" .build/{arm64,x86_64}-apple-macosx/release/SampleCatcher
cp Resources/AppIcon.icns "$app/Contents/Resources/"
sed "s/@VERSION@/$version/" Resources/Info.plist > "$app/Contents/Info.plist"

# Signed without an Apple developer account, so macOS wants to be told once that it's fine to open.
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ditto -c -k --keepParent "$app" build/SampleCatcher.zip
echo "Built $app $version for $(lipo -archs "$app/Contents/MacOS/SampleCatcher")"
