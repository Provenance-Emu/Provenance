#!/bin/bash
set -euo pipefail

[[ ${EFFECTIVE_PLATFORM_NAME:-} == -maccatalyst ]] || exit 0

source_dir="$SRCROOT/Extensions/macOS/SpotlightImporter"
bundle="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Library/Spotlight/Provenance.mdimporter"
build_version="${CURRENT_PROJECT_VERSION:-1}"
release_version="${MARKETING_VERSION:-1.0}"
minimum_macos="${MACOSX_DEPLOYMENT_TARGET:-13.0}"

mkdir -p "$bundle/Contents/MacOS"
python3 - "$source_dir/Info.plist" "$SRCROOT/Extensions/SpotlightImportExtension/Info.plist" \
    "$bundle/Contents/Info.plist" "$PRODUCT_BUNDLE_IDENTIFIER" "$build_version" "$release_version" "$minimum_macos" <<'PY'
from pathlib import Path
import plistlib
import sys

template, mobile, destination, app_identifier, build, version, minimum_macos = sys.argv[1:]
info = plistlib.loads(Path(template).read_bytes())
mobile_info = plistlib.loads(Path(mobile).read_bytes())
content_types = mobile_info["NSExtension"]["NSExtensionAttributes"]["CSSupportedContentTypes"]
info["CFBundleDocumentTypes"][0]["LSItemContentTypes"] = sorted(set(content_types))
info["CFBundleIdentifier"] = f"{app_identifier}.SpotlightImporter"
info["CFBundleVersion"] = build
info["CFBundleShortVersionString"] = version
info["LSMinimumSystemVersion"] = minimum_macos
Path(destination).write_bytes(plistlib.dumps(info))
PY

architecture_flags=()
read -ra architectures <<< "${ARCHS:-arm64}"
for architecture in "${architectures[@]}"; do
    architecture_flags+=(-arch "$architecture")
done

# mdworker loads this bundle in a native macOS process.
xcrun --sdk macosx clang -bundle -fobjc-arc -fvisibility=hidden -Wall -Wextra -Werror \
    "${architecture_flags[@]}" "-mmacosx-version-min=$minimum_macos" \
    -framework Foundation -framework CoreServices -framework UniformTypeIdentifiers \
    "$source_dir/SpotlightImporter.m" -o "$bundle/Contents/MacOS/ProvenanceSpotlightImporter"

if [[ ${CODE_SIGNING_ALLOWED:-YES} == YES ]]; then
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --timestamp=none \
        --entitlements "$source_dir/SpotlightImporter.entitlements" "$bundle"
fi
