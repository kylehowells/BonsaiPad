#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
device=YOUR_DEVICE_ID
xcodegen generate
xcodebuild -project BonsaiPad.xcodeproj -scheme BonsaiPad -configuration Release \
  -destination 'id=YOUR_DEVICE_UDID' -derivedDataPath DerivedData \
  -clonedSourcePackagesDirPath Vendor/Packages -allowProvisioningUpdates build
xcrun devicectl device install app --device "$device" DerivedData/Build/Products/Release-iphoneos/BonsaiPad.app
xcrun devicectl device process launch --device "$device" me.ikyle.BonsaiPad "$@"
