#!/bin/bash
source "$(dirname "$0")/toolchain.sh"
rm -f "$out/version"
cd "$out"
clang -isysroot "$SDKROOT" -target "$triple" -O2 -fvisibility=hidden -DZSTD_DISABLE_ASM=1 -DZSTD_LEGACY_SUPPORT=0 -DZSTD_TRACE=0 -I../../Vendor/CZstd -c ../../Vendor/CZstd/{common,decompress}/*.c
libtool -static -o libzreader.a ./*.o
rm -f ./*.o
cd ../..
for target in AgentSpeedStatusLineKit AgentSpeedCore; do
  find "Vendor/$target" -name '*.swift' -print | LC_ALL=C sort > "$out/$target.list"
  swiftc "${flags[@]}" -parse-as-library -whole-module-optimization -Osize -emit-module -emit-module-path "$out/$target.swiftmodule" -emit-library -static -module-name "$target" @"$out/$target.list" -o "$out/lib$target.a"
done
core_version > "$out/version"
