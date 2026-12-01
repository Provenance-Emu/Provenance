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
# Stage fixtures in a new app container even when the simulator already has skins installed.
bundle_id="org.provenance-emu.EmuSkins.smoke.$(uuidgen)"
destination="platform=iOS Simulator,id=$simulator"
smoke_test="EmuSkinsUITests/EmuSkinsUITests/testCatalogAndInstalledSkinPreview"
fixture="$app_dir/../UITesting/UITesting/Resources/GBC-Sunrise.deltaskin"
catalog="$app_dir/SmokeFixtures/catalog.json"

xcrun simctl bootstatus "$simulator"
build_args=(-project "$app_dir/EmuSkins.xcodeproj" -scheme EmuSkins -configuration Debug
    -destination "$destination" -derivedDataPath "$derived_data" -only-testing:"$smoke_test"
    -parallel-testing-enabled NO -skipPackagePluginValidation -skipMacroValidation
    CODE_SIGNING_ALLOWED=NO "EMUSKINS_BUNDLE_IDENTIFIER=$bundle_id")
xcodebuild build-for-testing "${build_args[@]}"

# This bundle identifier belongs exclusively to this invocation.
trap 'xcrun simctl uninstall "$simulator" "$bundle_id" >/dev/null 2>&1 || true' EXIT
xcrun simctl install "$simulator" "$derived_data/Build/Products/Debug-iphonesimulator/EmuSkins.app"
container="$(xcrun simctl get_app_container "$simulator" "$bundle_id" data)"
mkdir -p "$container/Documents/DeltaSkins/GBC-Sunrise.deltaskin" "$container/Library/Caches"
cp -R "$fixture/." "$container/Documents/DeltaSkins/GBC-Sunrise.deltaskin/"
cp "$catalog" "$container/Library/Caches/skin_store_catalog.json"
touch "$container/Library/Caches/skin_store_catalog.json"

TEST_RUNNER_EMUSKINS_SMOKE=1 xcodebuild test-without-building "${build_args[@]}"
