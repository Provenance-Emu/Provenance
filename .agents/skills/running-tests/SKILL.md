---
name: running-tests
description: 'Use when running or validating Provenance module unit tests (PVUI, PVLibrary, PVCoreBridgeRetro, standalone SPM modules) or doing a quick simulator build/lint check. Holds the exact xcodebuild/swift test invocations, schemes, and realm-core flags that are not guessable.'
---

# Quick validation commands

<!-- Relocated from the root AGENTS.md so it loads only when running tests, not every session. -->

```bash
# Lint changed Swift files
swiftlint lint --path <file>

# Build a standalone SPM module (Tier 0-2 only)
cd PV<Module> && swift build

# Test a standalone SPM module
cd PV<Module> && swift test

# PVUI unit tests (PVUIBaseTests + PVSwiftUITests). Use the committed
# PVUI-UnitTests scheme, not the auto-generated PVUI one: that also builds the
# snapshot suite, whose Prefire-generated code doesn't compile. On Xcode 26.6
# realm-core needs `-xcconfig` with OTHER_CFLAGS/OTHER_CPLUSPLUSFLAGS =
# $(inherited) -Wno-invalid-specialization (CI's Xcode 26.3 doesn't).
cd PVUI && xcodebuild test -scheme PVUI-UnitTests \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  CODE_SIGNING_ALLOWED=NO -skipPackagePluginValidation -skipMacroValidation

# PVLibrary tests: the committed PVLibrary-UnitTests scheme, through the
# package workspace (PVLibrary/PVLibrary.xcodeproj shadows Package.swift, and
# the auto-generated scheme has no test action). Same realm-core -xcconfig on
# Xcode 26.6. CI: pvlibrary-tests.yml (develop pushes + PRs via agent-validation).
cd PVLibrary && xcodebuild test -workspace .swiftpm/xcode/package.xcworkspace \
  -scheme PVLibrary-UnitTests -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -collect-test-diagnostics never CODE_SIGNING_ALLOWED=NO \
  -skipPackagePluginValidation -skipMacroValidation

# PVCoreBridgeRetro (thin wrapper) tests: PVLibRetroTests in Package.swift.
# Open the package in Xcode and select its test scheme, or use its package workspace.
# Ad-hoc signing is required for MoltenVK.
xcodebuild test -workspace PVCoreBridgeRetro/.swiftpm/xcode/package.xcworkspace -scheme PVCoreBridgeRetro \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
  -skipPackagePluginValidation -skipMacroValidation

# Xcode simulator build (full app, slow)
xcodebuild build -workspace Provenance.xcworkspace \
  -scheme "Provenance-Lite (AppStore)" \
  -destination "generic/platform=iOS Simulator" \
  CODE_SIGNING_ALLOWED=NO | xcpretty
```
