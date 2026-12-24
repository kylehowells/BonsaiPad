#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Vendor Models
# KHComponents is an access-controlled dependency; fail before large downloads.
if [ ! -f Vendor/KHComponents/Package.swift ]; then
  echo 'KHComponents access is required. Place its checkout at Vendor/KHComponents; see README.md.' >&2
  exit 1
fi
if [ ! -d Vendor/AppXplorer/server ]; then
  git clone https://github.com/kylehowells/App-Xplorer.git Vendor/AppXplorer
  git -C Vendor/AppXplorer checkout --detach 79fd46f41c09cf2dfaa3f56bb5e53bf833ef8bda
fi
tag=prism-b12178-03ec600
if [ ! -d Vendor/llama.cpp ]; then
  git clone --depth 1 --branch "$tag" https://github.com/PrismML-Eng/llama.cpp.git Vendor/llama.cpp
fi
if [ "$(git -C Vendor/llama.cpp describe --tags --exact-match 2>/dev/null || true)" != "$tag" ]; then
  git -C Vendor/llama.cpp fetch --depth 1 origin tag "$tag"
  git -C Vendor/llama.cpp checkout --detach "$tag"
fi
if [ ! -d Vendor/PrismFramework/build-apple/llama.xcframework ] || [ "$(cat Vendor/PrismFramework/.runtime-tag 2>/dev/null || true)" != "$tag" ]; then
  archive="Vendor/llama-$tag-xcframework.zip"
  curl -fL --retry 3 -C - -o "$archive" "https://github.com/PrismML-Eng/llama.cpp/releases/download/$tag/llama-$tag-xcframework.zip"
  echo "5b13aec8a7bbbf6c8648fb7bef824c5e4fac6c90fc6c72b0a0b574b3108d626f  $archive" | shasum -a 256 -c -
  unzip -q -o "$archive" -d Vendor/PrismFramework
  echo "$tag" > Vendor/PrismFramework/.runtime-tag
fi
if [ ! -d Vendor/SwiftBash ]; then
  git clone https://github.com/Cocoanetics/SwiftBash.git Vendor/SwiftBash
  git -C Vendor/SwiftBash checkout 94d85a9b9de6d756869ea1efdf498ac791e6c8f1
fi
if [ ! -d Vendor/Speculation/BonsaiSpeculation.xcframework ] || [ "$(cat Vendor/Speculation/.runtime-tag 2>/dev/null || true)" != "$tag" ]; then
  bash Scripts/build-speculation.sh
fi
if [ ! -d Vendor/LinuxRuntime/BonsaiLinux.xcframework ]; then
  bash Scripts/build-linux.sh
fi
xcodegen generate
echo 'Open BonsaiPad.xcodeproj, select your team and iPad, then Run. Download models in the app.'
