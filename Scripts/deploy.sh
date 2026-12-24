#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${BONSAI_DEVICE_ID:?Set BONSAI_DEVICE_ID to the device identifier from xcrun devicectl list devices.}"
: "${BONSAI_DEVICE_UDID:?Set BONSAI_DEVICE_UDID to the paired device UDID used by Xcode.}"
: "${BONSAI_DEVELOPMENT_TEAM:?Set BONSAI_DEVELOPMENT_TEAM to your Apple development team ID.}"
xcodegen generate
xcodebuild -project BonsaiPad.xcodeproj -scheme BonsaiPad -configuration Release \
  -destination "id=$BONSAI_DEVICE_UDID" -derivedDataPath DerivedData \
  -clonedSourcePackagesDirPath Vendor/Packages -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$BONSAI_DEVELOPMENT_TEAM" build
xcrun devicectl device install app --device "$BONSAI_DEVICE_ID" DerivedData/Build/Products/Release-iphoneos/BonsaiPad.app
xcrun devicectl device process launch --device "$BONSAI_DEVICE_ID" me.ikyle.BonsaiPad "$@"
