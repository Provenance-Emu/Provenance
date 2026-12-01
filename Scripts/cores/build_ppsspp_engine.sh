#!/bin/bash
# Build the SwiftPM native engine product for the four shipping Apple destinations.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
package="$root/Cores/PPSSPP"
out=${1:-"$root/build/ppsspp-engine"}
mkdir -p "$out"
out=$(cd "$out" && pwd)
stage=$(mktemp -d "$out/stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
args=()
for platform in iphoneos iphonesimulator appletvos appletvsimulator; do
    case "$platform" in
        iphoneos) triple=arm64-apple-ios17.0 ;;
        iphonesimulator) triple=arm64-apple-ios17.0-simulator ;;
        appletvos) triple=arm64-apple-tvos17.0 ;;
        appletvsimulator) triple=arm64-apple-tvos17.0-simulator ;;
    esac
    opts=(--build-system native --package-path "$package" --product PPSSPPEngine --configuration release
          --scratch-path "$out/$platform" --triple "$triple" --sdk "$(xcrun --sdk "$platform" --show-sdk-path)")
    PV_PPSSPP_BUILD_ENGINE=1 xcrun swift build "${opts[@]}" -j "${JOBS:-4}"
    bin=$(PV_PPSSPP_BUILD_ENGINE=1 xcrun swift build "${opts[@]}" --show-bin-path)
    mkdir "$stage/$platform"
    archive="$stage/$platform/libPPSSPPEngine.a"
    xcrun strip -S -o "$archive" "$bin/libPPSSPPEngine.a"
    args+=(-library "$archive" -headers "$package/SwiftPM/EngineHeaders")
done
xcodebuild -create-xcframework "${args[@]}" -output "$stage/PPSSPPEngine.xcframework"
ditto -c -k --keepParent "$stage/PPSSPPEngine.xcframework" "$stage/PPSSPPEngine.xcframework.zip"
mv "$stage/PPSSPPEngine.xcframework.zip" "$out/"
swift package compute-checksum "$out/PPSSPPEngine.xcframework.zip"
