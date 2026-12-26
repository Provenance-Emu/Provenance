import Foundation
import ProjectDescription

public enum DevSettings {

    /// Copies frameworks built by the workspace's vendored .xcodeproj files into the app and
    /// signs them (ad-hoc when signing is off). Tuist can't embed products of projects it
    /// doesn't generate; the matching `-framework` linker flags make Xcode build them first.
    public static func embedProjectFrameworksScript(products: [String]) -> TargetScript {
        .post(
            script: """
            set -euo pipefail
            dest="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}"
            mkdir -p "$dest"
            identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
            for fw in \(products.joined(separator: " ")); do
              src="${BUILT_PRODUCTS_DIR}/${fw}.framework"
              if [ ! -d "$src" ]; then
                echo "error: ${fw}.framework was not built (expected ${src}); is its project in Provenance-Dev.xcworkspace?"
                exit 1
              fi
              /usr/bin/rsync -a --delete --exclude Headers --exclude PrivateHeaders --exclude Modules "$src/" "$dest/${fw}.framework/"
              /usr/bin/codesign --force --sign "$identity" --preserve-metadata=identifier,entitlements --timestamp=none "$dest/${fw}.framework"
            done
            """,
            name: "Embed core frameworks",
            basedOnDependencyAnalysis: false
        )
    }
    /// Copies the unpacked slang shader library into the app as `SlangShaders/`
    /// (Scripts/shaders/fetch_slang_shaders.py; cached, so only the first build downloads).
    public static let embedSlangShadersScript: TargetScript = .post(
        script: """
        set -euo pipefail
        /bin/bash "${SRCROOT}/../Scripts/shaders/embed_slang_shaders.sh"
        """,
        name: "Embed slang shaders",
        basedOnDependencyAnalysis: false
    )

    /// Copies the PVLookup databases pinned in Scripts/lookup/databases.lock.json into the app's
    /// root, where PVLookup looks for them by default (cached, so only the first build downloads).
    public static let embedLookupDatabasesScript: TargetScript = .post(
        script: """
        set -euo pipefail
        /bin/bash "${SRCROOT}/../Scripts/lookup/embed_lookup_databases.sh"
        """,
        name: "Embed lookup databases",
        basedOnDependencyAnalysis: false
    )

    /// Base xcconfig for the project and every app target (repo-relative).
    public static let xcconfig: Path = .relativeToRoot("Dev/Config/Dev.xcconfig")

    /// Environment variable that adds the Dolphin app (and its package) to the generated project.
    public static let dolphinOptIn = "TUIST_DEV_DOLPHIN"

    /// Compilation condition that pulls PVDevHarness into a focused app.
    public static let harnessFlag = "PV_DEV_HARNESS"

    // MARK: Packages

    /// Local packages whose products the app links directly (Provenance-Lite (AppStore) minus cores).
    static let appLocalPackages: [String] = [
        "PVLibrary",
        "PVUI",
    ]

    static let remotePackages: [Package] = [
        .remote(url: "https://github.com/Provenance-Emu/PVMoltenVK.git", requirement: .exact("1.4.2")),
        .remote(url: "https://github.com/Provenance-Emu/PVThemes.git", requirement: .revision("e2ccd3f6ec0d89f45e784c84a19e5dbc890f0cf7")),
        .remote(url: "https://github.com/Provenance-Emu/PVLibraryServices.git", requirement: .revision("5e96a9890ab3cf75a7aee957e6312b8c147e742e")),
        .remote(url: "https://github.com/Provenance-Emu/PVAppExtensions.git", requirement: .revision("1f482e34eb3b6795602268bad207f6b8eeaf0f88")),
        .remote(url: "https://github.com/Provenance-Emu/PVCoreSDK.git", requirement: .revision("f72064c26dbf21e9dd8ecec3ec6360b3aa7174d0")),
        .remote(url: "https://github.com/Provenance-Emu/PVPlists.git", requirement: .exact("1.0.0")),
        .remote(url: "https://github.com/Provenance-Emu/PVFeatureFlags.git", requirement: .exact("1.0.0")),
        .remote(url: "https://github.com/Provenance-Emu/PVJIT.git", requirement: .exact("1.2.1")),
        .remote(url: "https://github.com/Provenance-Emu/PVLogging.git", requirement: .exact("1.0.1")),
        .remote(url: "https://github.com/Provenance-Emu/SteamController.git", requirement: .revision("55d2fe0484f4cc5ed3535033af6b0218621e37b2")),
        .remote(url: "https://github.com/ashleymills/Reachability.swift", requirement: .branch("master")),
        .remote(url: "https://github.com/RxSwiftCommunity/RxDataSources.git", requirement: .upToNextMajor(from: "5.0.2")),
        .remote(url: "https://github.com/ZipArchive/ZipArchive.git", requirement: .exact("2.4.3")),
        .remote(url: "https://github.com/jdg/MBProgressHUD.git", requirement: .upToNextMajor(from: "1.2.0")),
        .remote(url: "https://github.com/realm/realm-swift.git", requirement: .upToNextMajor(from: "20.0.3")),
        .remote(url: "https://github.com/sindresorhus/Defaults.git", requirement: .upToNextMajor(from: "9.0.2")),
        .remote(url: "https://github.com/theappcapital/SiriusRating-iOS.git", requirement: .upToNextMajor(from: "1.0.8")),
        .remote(url: "https://github.com/FlineDev/FreemiumKit.git", requirement: .upToNextMajor(from: "1.19.0")),
        .remote(url: "https://github.com/SvenTiigi/WhatsNewKit.git", requirement: .upToNextMajor(from: "2.2.1")),
        .remote(url: "https://github.com/krzyzanowskim/OpenSSL", requirement: .upToNextMajor(from: "3.3.2000")),
    ]

    /// Every local package the apps need, each exactly once (a duplicate `.local(path:)`
    /// fails `tuist generate`). Sorted for stable output.
    public static func localPackagePaths(for apps: [FocusedApp]) -> [String] {
        var paths = Set(appLocalPackages)
        for app in apps {
            for core in app.allCores {
                for link in core.links {
                    if case let .package(path, _) = link { paths.insert(path) }
                }
            }
        }
        if apps.contains(where: { $0.flags.contains(harnessFlag) }) {
            paths.insert("PVDevHarness")
        }
        return paths.sorted()
    }

    public static func packages(for apps: [FocusedApp]) -> [Package] {
        localPackagePaths(for: apps).map { .local(path: .relativeToRoot($0)) } + remotePackages
    }

    /// Package products every focused app links (Provenance-Lite (AppStore) minus its cores).
    public static let appDependencies: [TargetDependency] = [
        .package(product: "SteamController"),
        .package(product: "Reachability"),
        .package(product: "RxDataSources"),
        .package(product: "ZipArchive"),
        .package(product: "PVEmulatorCore"),
        .package(product: "PVCoreAudio"),
        .package(product: "PVWebServerHost"),
        .package(product: "PVLibrary"),
        .package(product: "PVLogging"),
        .package(product: "MBProgressHUD"),
        .package(product: "RealmSwift", type: .runtimeEmbedded),
        .package(product: "PVThemes"),
        .package(product: "PVPlists"),
        .package(product: "PVSettings"),
        .package(product: "PVUI"),
        .package(product: "Defaults"),
        .package(product: "SiriusRating", condition: .when([.ios, .catalyst])),
        .package(product: "FreemiumKit"),
        .package(product: "PVFeatureFlags"),
        .package(product: "WhatsNewKit", condition: .when([.ios, .catalyst])),
        .package(product: "OpenSSL"),
        .package(product: "JITManager"),
        .package(product: "PVJIT"),
        .sdk(name: "z", type: .library),
        .sdk(name: "c++", type: .library),
        .sdk(name: "xml2", type: .library),
        .sdk(name: "bz2", type: .library),
    ]

    // MARK: Resources (Provenance-Lite (AppStore) resources phase)

    public static let appResources: ResourceFileElements = [
        .glob(pattern: .relativeToRoot("Provenance/*.lproj/InfoPlist.strings")),
        .glob(pattern: .relativeToRoot("Provenance/Resources/*.lproj/Strings.strings")),
        .glob(pattern: .relativeToRoot("Provenance/Resources/AppStoreAssets-Lite.xcassets")),
        .glob(pattern: .relativeToRoot("Provenance/Resources/Assets-Lite.xcassets")),
        .glob(pattern: .relativeToRoot("Provenance/Resources/ColoredIcons.xcassets")),
        .folderReference(path: .relativeToRoot("Provenance/Resources/Settings.bundle")),
        .glob(pattern: .relativeToRoot("Provenance/licenses.html")),
        .glob(pattern: .relativeToRoot("CONTRIBUTORS.md")),
        .glob(pattern: .relativeToRoot("SYSTEMS.md")),
        .glob(pattern: .relativeToRoot("ProvenanceTV/LaunchImageTV.png"), inclusionCondition: .when([.tvos])),
        .glob(pattern: .relativeToRoot("ProvenanceTV/TVAssets.xcassets"), inclusionCondition: .when([.tvos])),
        .glob(pattern: .relativeToRoot("ProvenanceTV/LaunchScreenTV.storyboard"), inclusionCondition: .when([.tvos])),
        .glob(pattern: .relativeToRoot("ProvenanceTV/Story Boards/*.lproj/*.storyboard"), inclusionCondition: .when([.tvos])),
    ]

    // MARK: Settings

    /// Project-level settings (the shipping project's COMMON block that is not in Build.xcconfig).
    public static let projectSettings: Settings = .settings(
        base: [
            "CLANG_CXX_LANGUAGE_STANDARD": "gnu++20",
            "ENABLE_BITCODE": "NO",
            "SWIFT_VERSION": "5.0",
        ],
        configurations: [
            .debug(name: .debug, xcconfig: xcconfig),
            .release(name: .release, xcconfig: xcconfig),
        ],
        defaultSettings: .recommended
    )

    /// Target settings for a focused app. Bundle id and product name are per configuration
    /// (a target-level PRODUCT_BUNDLE_IDENTIFIER from `Target.bundleId` would also work, but
    /// per-configuration keeps the iCube pattern and lets Release differ later).
    public static func appSettings(for app: FocusedApp) -> Settings {
        let perConfiguration: SettingsDictionary = [
            "ALPHA_BUNDLE_SUFFIX": .string(".dev.\(app.slug)"),
            "PRODUCT_BUNDLE_IDENTIFIER": "$(ORG_PREFIX).$(PROJECT_NAME:lower)$(ALPHA_BUNDLE_SUFFIX)",
            "PRODUCT_NAME": .string(app.name),
        ]
        var base: SettingsDictionary = [
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS": .string((["$(inherited)", "PV_DEV"] + app.flags).joined(separator: " ")),
            "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
            "CODE_SIGN_STYLE": "Automatic",
            "GCC_PREPROCESSOR_DEFINITIONS": ["$(inherited)", "APP_STORE=1", "GL_SILENCE_DEPRECATION=1"],
            "OTHER_SWIFT_FLAGS": ["$(inherited)", "-DAPP_STORE", "-DAPPSTORE"],
            "LD_RUNPATH_SEARCH_PATHS": [
                "$(inherited)", "@executable_path/Frameworks", "@loader_path/Frameworks",
                "@executable_path/Frameworks/MoltenVK.framework",
            ],
            "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
            // Tuist's .recommended defaults inject the more specific appletvos*/appletvsimulator*
            // keys, which outrank an [sdk=appletv*] override. Pin them (iCube lesson).
            "ASSETCATALOG_COMPILER_APPICON_NAME[sdk=appletvos*]": "App Icon & Top Shelf Image",
            "ASSETCATALOG_COMPILER_APPICON_NAME[sdk=appletvsimulator*]": "App Icon & Top Shelf Image",
            "ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS": "YES",
            "INFOPLIST_KEY_LSApplicationCategoryType": "public.app-category.arcade-games",
            "SUPPORTS_MACCATALYST": app.isCatalyst ? "YES" : "NO",
            "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD": app.isCatalyst ? "NO" : "YES",
            "SWIFT_EMIT_LOC_STRINGS": "YES",
            "MTL_FAST_MATH": "YES",
            "DEAD_CODE_STRIPPING": "YES",
        ]
        // Intel is unsupported (2026-10-12): no Intel Mac can run the Xcode we need, so the dev apps
        // build arm64 only on simulator SDKs. Device SDKs are arm64 anyway. This also means the
        // prebuilt cores (PVlibAzahar) need no x86_64 slice and SwiftPM targets need no per-arch
        // source lists.
        base["EXCLUDED_ARCHS[sdk=iphonesimulator*]"] = "x86_64"
        base["EXCLUDED_ARCHS[sdk=appletvsimulator*]"] = "x86_64"
        if app.isCatalyst {
            base["ARCHS"] = "arm64"
            base["LD_RUNPATH_SEARCH_PATHS"] = ["$(inherited)", "@executable_path/../Frameworks"]
            base["CODE_SIGN_ENTITLEMENTS"] = "$(PV_REPO_ROOT)/Provenance/Provenance-Catalyst-AppStore.entitlements"
        }
        base.merge(app.linkerSettings) { _, new in new }
        return .settings(
            base: base,
            configurations: [
                .debug(name: .debug, settings: perConfiguration, xcconfig: xcconfig),
                .release(name: .release, settings: perConfiguration, xcconfig: xcconfig),
            ],
            defaultSettings: .recommended(excluding: ["ASSETCATALOG_COMPILER_LAUNCHIMAGE_NAME"])
        )
    }
}
