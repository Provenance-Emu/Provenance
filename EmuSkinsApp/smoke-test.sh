#!/usr/bin/env bash
# Run the catalog and installed-preview smoke on a dedicated, booted iOS simulator.
set -euo pipefail

if [[ $# -ne 1 ]]; then
    echo "Usage: $0 <booted-ios-simulator-udid>" >&2
    exit 64
fi

simulator="$1"
app_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
derived_data="${EMUSKINS_DERIVED_DATA:-$app_dir/../build/EmuSkinsSmoke}"
bundle_id="org.provenance-emu.EmuSkins"
destination="platform=iOS Simulator,id=$simulator"
smoke_test="EmuSkinsUITests/EmuSkinsUITests/testCatalogAndInstalledSkinPreview"
fixture="$app_dir/../UITesting/UITesting/Resources/GBC-Sunrise.deltaskin"
catalog="$app_dir/SmokeFixtures/catalog.json"

xcrun simctl bootstatus "$simulator"
build_args=(-project "$app_dir/EmuSkins.xcodeproj" -scheme EmuSkins -configuration Debug
    -destination "$destination" -derivedDataPath "$derived_data" -only-testing:"$smoke_test"
    -parallel-testing-enabled NO -skipPackagePluginValidation -skipMacroValidation
    CODE_SIGNING_ALLOWED=NO ARCHS=arm64)
xcodebuild build-for-testing "${build_args[@]}"

xcrun simctl terminate "$simulator" "$bundle_id" 2>/dev/null || true
xcrun simctl install "$simulator" "$derived_data/Build/Products/Debug-iphonesimulator/EmuSkins.app"
container="$(xcrun simctl get_app_container "$simulator" "$bundle_id" data)"
mkdir -p "$container/Documents/DeltaSkins/GBC-Sunrise.deltaskin" "$container/Library/Caches"
cp -R "$fixture/." "$container/Documents/DeltaSkins/GBC-Sunrise.deltaskin/"
cp "$catalog" "$container/Library/Caches/skin_store_catalog.json"
touch "$container/Library/Caches/skin_store_catalog.json"

xcodebuild test-without-building "${build_args[@]}"
