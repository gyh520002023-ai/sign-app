#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

xcodegen generate

xcodebuild -resolvePackageDependencies -project SignApp.xcodeproj -scheme SignApp

rm -rf build
mkdir -p build/Payload

xcodebuild build \
  -project SignApp.xcodeproj \
  -scheme SignApp \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO

APP_PATH="build/DerivedData/Build/Products/Release-iphoneos/SignApp.app"
test -d "$APP_PATH"
cp -R "$APP_PATH" build/Payload/
cd build && zip -qr SignApp-unsigned.ipa Payload && cd ..
ls -lh build/SignApp-unsigned.ipa
