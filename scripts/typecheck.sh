#!/bin/bash
source "$(dirname "$0")/toolchain.sh"
ensure_core
swiftc "${flags[@]}" -parse-as-library -typecheck -import-objc-header Sources/Telemetry.h Sources/*.swift
