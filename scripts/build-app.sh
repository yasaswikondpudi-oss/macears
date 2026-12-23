#!/bin/bash
# Builds build/MacEars.app for this Mac, and a ZIP of it.
#
#   scripts/build-app.sh [version]
#   ARCHS="arm64 x86_64" scripts/build-app.sh [version]     for Apple silicon and Intel Macs
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1:-1.0.0}
app="build/MacEars.app"
programs=()

for arch in ${ARCHS:-$(uname -m)}; do
    swift build -c release --arch "$arch" --product MacEars
    programs+=("$(swift build -c release --arch "$arch" --show-bin-path)/MacEars")
done

rm -rf "$app" build/MacEars.zip
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create -output "$app/Contents/MacOS/MacEars" "${programs[@]}"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
sed "s/@VERSION@/$version/" Resources/Info.plist > "$app/Contents/Info.plist"

# Signed without an Apple developer account, so macOS wants to be told once that it's fine to open.
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ditto -c -k --keepParent "$app" build/MacEars.zip
echo "Built $app $version for $(lipo -archs "$app/Contents/MacOS/MacEars")"
