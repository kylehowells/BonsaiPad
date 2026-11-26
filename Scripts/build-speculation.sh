#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source_dir="$PWD/Vendor/llama.cpp"
output_dir="$PWD/Vendor/Speculation"
mkdir -p "$output_dir"
for platform in iphoneos iphonesimulator; do
  build_dir="$output_dir/$platform"
  cmake -S "$source_dir" -B "$build_dir" -G Ninja \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$platform" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
    -DGGML_METAL=OFF -DGGML_ACCELERATE=OFF -DGGML_OPENMP=OFF \
    -DLLAMA_BUILD_COMMON=ON -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
    -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_SERVER=OFF -DLLAMA_CURL=OFF -DLLAMA_OPENSSL=OFF
  cmake --build "$build_dir" --target llama-common --parallel 6
  libtool -static -o "$output_dir/libBonsaiSpeculation-$platform.a" "$build_dir/common/libllama-common.a" "$build_dir/common/libllama-common-base.a"
done
rm -rf "$output_dir/BonsaiSpeculation.xcframework"
xcodebuild -create-xcframework \
  -library "$output_dir/libBonsaiSpeculation-iphoneos.a" \
  -library "$output_dir/libBonsaiSpeculation-iphonesimulator.a" \
  -output "$output_dir/BonsaiSpeculation.xcframework"
git -C "$source_dir" describe --tags --exact-match > "$output_dir/.runtime-tag"
