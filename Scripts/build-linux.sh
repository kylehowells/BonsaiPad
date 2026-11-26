#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
runtime="$PWD/Vendor/LinuxRuntime"
source_dir="$PWD/Vendor/LinuxRunner"
revision=e3bcd4e1a65609526f8053fe574709c910034213
mkdir -p "$runtime"
lock_dir="$runtime/.build-lock"
if ! mkdir "$lock_dir" 2>/dev/null; then
  echo "Another Linux build is running ($lock_dir)." >&2
  exit 1
fi
trap 'rmdir "$lock_dir"' EXIT
if [ ! -d "$source_dir/.git" ]; then
  git clone https://github.com/mxhm11cr/LinuxRunner.git "$source_dir"
  git -C "$source_dir" checkout --detach "$revision"
fi
test "$(git -C "$source_dir" rev-parse HEAD)" = "$revision"

# The Darwin SDK exports libarchive but omits its public headers. Use the
# installed libarchive headers at build time; link Apple's system library.
archive_include="${BONSAI_ARCHIVE_HEADERS:-/opt/local/include}"
if [ ! -f "$archive_include/archive.h" ]; then
  archive_include="$(brew --prefix libarchive)/include"
fi
test -f "$archive_include/archive.h"
meson setup "$source_dir/build-mac" "$source_dir" --reconfigure -Dbuildtype=release -Djit=false -Djit_emit=false -Dno_crlf=true
ninja -C "$source_dir/build-mac" ish tools/fakefsify

if [ ! -f "$runtime/LinuxRoot.tar.gz" ] || ! gzip -t "$runtime/LinuxRoot.tar.gz"; then
  archive="$PWD/Vendor/alpine-minirootfs-3.23.8-aarch64.tar.gz"
  curl -fL --retry 3 https://dl-cdn.alpinelinux.org/alpine/v3.23/releases/aarch64/alpine-minirootfs-3.23.8-aarch64.tar.gz -o "$archive"
  echo "3f1bd6811370264cc363bb991ff15ac67621b239ea6e25ff2eb22af3d0641473  $archive" | shasum -a 256 -c -
  root="$PWD/Vendor/LinuxRoot"
  if [ ! -d "$root" ]; then "$source_dir/build-mac/tools/fakefsify" "$archive" "$root"; fi
  # Build-machine DNS is used only to prepare packages. The bundled image
  # runs offline; apk can be used explicitly when networking is available.
  dns=$(scutil --dns | awk '/nameserver\[0\] : [0-9]+\./ { if ($3 != "100.100.100.100") { print $3; exit } }')
  "$source_dir/build-mac/ish" -f "$root" /bin/sh -c "echo nameserver ${dns:-1.1.1.1} > /etc/resolv.conf; apk add --no-cache python3 py3-pip lua5.4 tcc tcc-dev tcc-libs-static make go"
  "$source_dir/build-mac/ish" -f "$root" /bin/sh -c 'printf "package main\nimport \"fmt\"\nfunc main(){fmt.Println(\"Go cache ready\")}\n" > /tmp/bonsai-warm.go; go run /tmp/bonsai-warm.go; rm /tmp/bonsai-warm.go'
  ln -sf fakefsify "$source_dir/build-mac/tools/unfakefsify"
  "$source_dir/build-mac/tools/unfakefsify" "$root" "$runtime/LinuxRoot.pending.tar.gz"
  gzip -t "$runtime/LinuxRoot.pending.tar.gz"
  mv "$runtime/LinuxRoot.pending.tar.gz" "$runtime/LinuxRoot.tar.gz"
fi
gzip -t "$runtime/LinuxRoot.tar.gz"

for platform in iphoneos iphonesimulator; do
  sdk=$(xcrun --sdk "$platform" --show-sdk-path)
  triple=arm64-apple-ios18.0
  if [ "$platform" = iphonesimulator ]; then triple=arm64-apple-ios18.0-simulator; fi
  build_dir="$source_dir/build-$platform"
  cross="$runtime/$platform.cross"
  cat > "$cross" <<EOF
[binaries]
c = 'clang'
ar = 'ar'
[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
[built-in options]
c_args = ['-target', '$triple', '-isysroot', '$sdk']
c_link_args = ['-target', '$triple', '-isysroot', '$sdk']
[properties]
needs_exe_wrapper = true
EOF
  meson setup "$build_dir" "$source_dir" --cross-file "$cross" --reconfigure -Dbuildtype=release -Djit=false -Djit_emit=false -Dno_crlf=true
  ninja -C "$build_dir" libish.a libish_emu.a libfakefs.a
  flags=(-target "$triple" -isysroot "$sdk" -O2 -DGUEST_ARM64=1 -DENGINE_ASBESTOS=1 -D_XOPEN_SOURCE=700 -D_DARWIN_C_SOURCE -I "$source_dir" -I "$build_dir" -I "$archive_include" -I App)
  xcrun clang "${flags[@]}" -c App/BonsaiLinux.c -o "$runtime/bridge-$platform.o"
  xcrun clang "${flags[@]}" -c "$source_dir/tools/fakefs.c" -o "$runtime/import-$platform.o"
  libtool -static -o "$runtime/libBonsaiLinux-$platform.a" "$build_dir/libish.a" "$build_dir/libish_emu.a" "$build_dir/libfakefs.a" "$runtime/bridge-$platform.o" "$runtime/import-$platform.o"
done
rm -rf "$runtime/BonsaiLinux.xcframework"
xcodebuild -create-xcframework -library "$runtime/libBonsaiLinux-iphoneos.a" -library "$runtime/libBonsaiLinux-iphonesimulator.a" -output "$runtime/BonsaiLinux.xcframework"
shasum -a 256 "$runtime/LinuxRoot.tar.gz"
