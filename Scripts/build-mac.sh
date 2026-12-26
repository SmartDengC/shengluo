#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p .build/tmp .build/module-cache dist
export TMPDIR="$PWD/.build/tmp/"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
staging="$PWD/.build/Shengluo.app"
mkdir -p "$staging/Contents/MacOS" "$staging/Contents/Resources/Prompts"
cp Resources/Prompts/*.txt "$staging/Contents/Resources/Prompts/"
cp Resources/AppIcon.icns "$staging/Contents/Resources/AppIcon.icns"
cp Resources/Info.plist "$staging/Contents/Info.plist"

for arch in arm64 x86_64; do
    xcrun --sdk macosx swiftc -swift-version 6 -O -whole-module-optimization \
        -target "$arch-apple-macosx15.0" -sdk "$sdk" \
        -module-cache-path "$PWD/.build/module-cache/$arch" \
        -module-name Shengluo Sources/*.swift -o ".build/Shengluo-$arch"
done

binary="$staging/Contents/MacOS/Shengluo"
xcrun lipo -create .build/Shengluo-arm64 .build/Shengluo-x86_64 -output "$binary"
xcrun lipo "$binary" -verify_arch arm64
xcrun lipo "$binary" -verify_arch x86_64
identity="${SHENGLUO_SIGN_IDENTITY:--}"
/usr/bin/codesign --force --sign "$identity" "$staging"
/usr/bin/codesign --verify --strict "$staging"
/usr/bin/plutil -lint "$staging/Contents/Info.plist"
rm -rf dist/Shengluo.app
mv "$staging" dist/Shengluo.app
xcrun lipo -archs dist/Shengluo.app/Contents/MacOS/Shengluo
printf 'Created %s\n' "$PWD/dist/Shengluo.app"
