set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${SDKROOT:-}" ]]; then
    SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
fi
export SDKROOT
triple=arm64-apple-macos14.0
mkdir -p .build/lib
out="$PWD/.build/lib"
flags=(-sdk "$SDKROOT" -target "$triple" -I "$out" -I "$PWD/Vendor/CZstd" -swift-version 6)

# The Swift compiler cannot reuse a module made for a different SDK.
core_version() {
    {
        printf '%s\n' "$SDKROOT" "$triple"
        swiftc -version
        xcrun --sdk "$SDKROOT" --show-sdk-version
        shasum -a 256 scripts/core.sh scripts/toolchain.sh
        find Vendor/{AgentSpeedCore,AgentSpeedStatusLineKit,CZstd} -type f |
            LC_ALL=C sort | while IFS= read -r file; do printf '%s\0' "$file"; done |
            xargs -0 shasum -a 256
    } | shasum -a 256 | awk '{print $1}'
}
ensure_core() {
    if [[ ! -f "$out/libAgentSpeedCore.a" || ! -f "$out/libAgentSpeedStatusLineKit.a" ||
          ! -f "$out/libzreader.a" || ! -f "$out/AgentSpeedCore.swiftmodule" ||
          ! -f "$out/AgentSpeedStatusLineKit.swiftmodule" || ! -f "$out/version" ||
          "$(cat "$out/version")" != "$(core_version)" ]]; then
        ./scripts/core.sh
    fi
}
