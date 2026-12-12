#!/bin/bash
source "$(dirname "$0")/toolchain.sh"
ensure_core
for src in System Cooling; do
  clang -isysroot "$SDKROOT" -target "$triple" -O2 -c "Sources/$src.c" -o ".build/$src.o"
done
swiftc "${flags[@]}" -Osize -whole-module-optimization -parse-as-library -import-objc-header Sources/Telemetry.h \
  -Xlinker -dead_strip -L "$out" -lAgentSpeedCore -lAgentSpeedStatusLineKit -lzreader \
  -framework IOKit -framework CoreFoundation .build/Cooling.o .build/System.o "$@"
