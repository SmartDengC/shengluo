#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p .build/ios-derived

xcodebuild \
  -project ios/ShengluoIOS.xcodeproj \
  -scheme ShengluoIOS \
  -destination 'generic/platform=iOS Simulator' \
  -configuration Debug \
  -derivedDataPath .build/ios-derived \
  CODE_SIGNING_ALLOWED=NO \
  build
