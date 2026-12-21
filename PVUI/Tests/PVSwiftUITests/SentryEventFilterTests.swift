//
//  SentryEventFilterTests.swift
//  PVSwiftUITests
//

import Testing
@testable import PVSwiftUI

@Suite("SentryEventFilter", .serialized)
struct SentryEventFilterTests {

    @Test("Drops HTTPClientError for external artwork CDN 503")
    func dropsExternalCDNHTTPClientError() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "HTTPClientError",
            exceptionValue: "HTTP Client Error with status code: 503",
            exceptionType: "HTTPClientError",
            level: "error",
            transaction: "PVEmulatorViewController",
            requestURL: nil,
            title: nil,
            tags: ["url": "https://cdn.thegamesdb.net/images/original/boxart/back/5223-1.jpg"],
            frames: []
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Keeps HTTPClientError for app-owned hosts")
    func keepsAppOwnedHTTPClientError() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "HTTPClientError",
            exceptionValue: "HTTP Client Error with status code: 404",
            exceptionType: "HTTPClientError",
            level: "error",
            transaction: nil,
            requestURL: "https://provenance-emu.com/api/v1/games",
            title: nil,
            tags: [:],
            frames: []
        )
        #expect(SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops mx_cpu_exception inside emulator frames")
    func dropsEmulatorCPUException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: "CachedInterpreter::Run", filename: nil, package: nil, inApp: false)
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Keeps mx_cpu_exception outside emulator")
    func keepsNonEmulatorCPUException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: "LibraryView.body", filename: "LibraryView.swift", package: "Provenance", inApp: true)
            ]
        )
        #expect(SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops HTTPClientError 404 from libretro thumbnails (PROVENANCE-17Y)")
    func dropsLibretroThumbnail404() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "HTTPClientError",
            exceptionValue: "HTTP Client Error with status code: 404",
            exceptionType: "HTTPClientError",
            level: "error",
            transaction: nil,
            requestURL: "https://thumbnails.libretro.com/Nintendo%20-%20Wii/Named_Boxarts/WWE%20'13%20(Europe).png",
            title: nil,
            tags: [:],
            frames: []
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops 404 from HEAD existence probes on any host")
    func dropsHEADProbe404() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "HTTPClientError",
            exceptionValue: "HTTP Client Error with status code: 404",
            exceptionType: "HTTPClientError",
            level: "error",
            transaction: nil,
            requestURL: "https://provenance-emu.com/api/v1/games",
            requestMethod: "HEAD",
            title: nil,
            tags: [:],
            frames: []
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops unsymbolicated mx_cpu_exception with no app frames (PROVENANCE-251)")
    func dropsSystemOnlyCPUException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec totalSampledTime:154.011 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_pthread.dylib", inApp: false),
                SentryEventFrame(function: nil, filename: nil, package: "AudioToolboxCore", inApp: false)
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops mx_cpu_exception from Core Animation compositing with no app frames (ICUBE-171)")
    func dropsSystemCompositingCPUException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec totalSampledTime:177.877 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: "start_wqthread", filename: nil, package: "libsystem_pthread.dylib", inApp: false),
                SentryEventFrame(function: "_dispatch_source_invoke", filename: nil, package: "libdispatch.dylib", inApp: false),
                SentryEventFrame(function: "CAImageQueueDidComposite", filename: nil, package: "QuartzCore", inApp: false),
                SentryEventFrame(function: "layer_composited", filename: nil, package: "QuartzCore", inApp: false),
                SentryEventFrame(function: "__CFAllocateObject", filename: nil, package: "CoreFoundation", inApp: false),
                SentryEventFrame(function: "_xzm_malloc_tc", filename: nil, package: "libsystem_malloc.dylib", inApp: false)
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops unsymbolicated mx_cpu_exception in an emulator binary")
    func dropsEmulatorBinaryCPUException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "PVCoreAudio", inApp: false)
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Keeps unsymbolicated mx_cpu_exception in a PV* framework")
    func keepsPVFrameworkCPUException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_pthread.dylib", inApp: false),
                SentryEventFrame(function: nil, filename: nil, package: "PVLibrary", inApp: false)
            ]
        )
        #expect(SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops unsymbolicated mx_cpu_exception in an emulator-host executable (ICUBE-KQ)")
    func dropsEmulatorHostBinaryCPUException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec totalSampledTime:160.504 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_pthread.dylib", inApp: false),
                SentryEventFrame(function: nil, filename: nil, package: "iCube", inApp: true)
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops unsymbolicated mx_cpu_exception in the iFly host binary")
    func dropsIFlyHostBinaryCPUException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "iFly", inApp: true)
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops mx_cpu_exception tagged emulating:true (ICUBE-T4)")
    func dropsEmulatingTaggedCPUException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec totalSampledTime:142.413 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: ["emulating": "true"],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "SomeApp", inApp: true)
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops untagged Dolphin CachedInterpreter CPU exception from the iCube binary (ICUBE-AP)")
    func dropsUntaggedICubeCachedInterpreterCPUException() {
        // On-device MetricKit shape of ICUBE-AP: no `emulating` tag (delivered on a later
        // launch), unsymbolicated frames, and Dolphin linked into the iCube main executable.
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec totalSampledTime:157.993 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_pthread.dylib", inApp: false),
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_pthread.dylib", inApp: false),
                SentryEventFrame(function: nil, filename: nil, package: "libc++.1.dylib", inApp: false),
                SentryEventFrame(
                    function: nil,
                    filename: nil,
                    package: "/private/var/containers/Bundle/Application/UUID/iCube.app/iCube",
                    inApp: true
                ),
                SentryEventFrame(function: nil, filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(function: nil, filename: nil, package: "iCube", inApp: true)
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops tagged Dolphin CachedInterpreter CPU exception from the iCube binary (ICUBE-CV)")
    func dropsTaggedICubeCachedInterpreterCPUException() {
        // On-device MetricKit shape of ICUBE-CV while a game is running: two unsymbolicated
        // frames (the iCube main executable over `thread_start`) and the `emulating` tag.
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec totalSampledTime:135.49 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: "EmuContainerViewController",
            requestURL: nil,
            title: nil,
            tags: ["emulating": "true", "jit": "none", "gfx_backend": "Metal"],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_pthread.dylib", inApp: false),
                SentryEventFrame(function: nil, filename: nil, package: "iCube", inApp: true)
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops untagged two-frame Dolphin CPU exception from the iCube binary (ICUBE-CV)")
    func dropsUntaggedTwoFrameICubeCPUException() {
        // Most ICUBE-CV events arrive on a later launch without the `emulating` tag; the
        // emulator-host binary check alone must drop them.
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec totalSampledTime:135.49 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_pthread.dylib", inApp: false),
                SentryEventFrame(
                    function: nil,
                    filename: nil,
                    package: "/private/var/containers/Bundle/Application/UUID/iCube.app/iCube",
                    inApp: true
                )
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

}

extension SentryEventFilterTests {
    @Test("Drops symbolicated Dolphin CachedInterpreter CPU exception (ICUBE-AP)")
    func dropsSymbolicatedCachedInterpreterCPUException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec totalSampledTime:157.993 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: "Core::EmuThread", filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(function: "Core::CpuThread", filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(function: "CachedInterpreter::Run", filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(
                    function: "CachedInterpreter::MicroOpHandlers::ADD_IMM32<T>",
                    filename: nil,
                    package: "iCube",
                    inApp: true
                )
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops symbolicated Dolphin paired-single CPU exception (ICUBE-12K)")
    func dropsSymbolicatedPairedSingleCPUException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec totalSampledTime:138.348 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: "Core::System::GetPowerPC", filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(function: "PowerPC::PowerPCManager::RunLoop", filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(function: "CachedInterpreter::Run", filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(function: "CachedInterpreter::ExecuteOneBlock", filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(function: "CachedInterpreter::InterpretDirect<T>", filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(function: "Interpreter::ps_madds0", filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(function: "(anonymous namespace)::FmaSingle", filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(function: "(anonymous namespace)::BothResultsOk", filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(
                    function: "(anonymous namespace)::BothZeroOrFiniteAtLeast<T>",
                    filename: nil,
                    package: "iCube",
                    inApp: true
                )
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops symbolicated Dolphin ADD_RR CPU exception tagged emulating:false (ICUBE-13Z)")
    func dropsSymbolicatedAddRRCPUExceptionAfterEmulation() {
        // MetricKit delivered the report after emulation ended, so `emulating` is false.
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec totalSampledTime:164.109 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: ["emulating": "false"],
            frames: [
                SentryEventFrame(function: "thread_start", filename: nil, package: "libsystem_pthread.dylib", inApp: false),
                SentryEventFrame(function: "_pthread_start", filename: nil, package: "libsystem_pthread.dylib", inApp: false),
                SentryEventFrame(function: "Core::EmuThread", filename: "Core.cpp", package: "iCube", inApp: true),
                SentryEventFrame(function: "Core::CpuThread", filename: "Core.cpp", package: "iCube", inApp: true),
                SentryEventFrame(function: "CPU::CPUManager::Run", filename: "CPU.cpp", package: "iCube", inApp: true),
                SentryEventFrame(function: "PowerPC::PowerPCManager::RunLoop", filename: "PowerPC.cpp", package: "iCube", inApp: true),
                SentryEventFrame(function: "CachedInterpreter::Run", filename: "CachedInterpreter.cpp", package: "iCube", inApp: true),
                SentryEventFrame(
                    function: "CachedInterpreter::MicroOpHandlers::ADD_RR_body",
                    filename: "CachedInterpreter.cpp",
                    package: "iCube",
                    inApp: true
                )
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Keeps emulator-host mx_cpu_exception that also runs through a PV* framework")
    func keepsEmulatorHostWithPVFrameworkCPUException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(function: nil, filename: nil, package: "PVLibrary", inApp: false)
            ]
        )
        #expect(SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Keeps unsymbolicated mx_cpu_exception in a non-emulator main executable")
    func keepsUnsymbolicatedMainExecutableCPUException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_cpu_exception",
            exceptionValue: "MXCPUException totalCPUTime:90 sec",
            exceptionType: "MXCPUException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_pthread.dylib", inApp: false),
                SentryEventFrame(function: nil, filename: nil, package: "Provenance", inApp: true)
            ]
        )
        #expect(SentryEventFilter.shouldReport(snapshot))
    }

}

extension SentryEventFilterTests {
    @Test("Drops mx_disk_write_exception in artwork pipeline")
    func dropsArtworkDiskWriteException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_disk_write_exception",
            exceptionValue: "MXDiskWriteException totalWritesCaused:4,294.969 MB",
            exceptionType: "MXDiskWriteException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(
                    function: "closure in ArtworkSearchQueue.retryFailedArtworkDownloads",
                    filename: "ArtworkSearchQueue.swift",
                    package: "Provenance",
                    inApp: true
                )
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops unsymbolicated Dolphin save-state disk write from the iCube binary (ICUBE-BC)")
    func dropsEmulatorHostDiskWriteException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_disk_write_exception",
            exceptionValue: "MXDiskWriteException totalWritesCaused:4,353.837 MB",
            exceptionType: "MXDiskWriteException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_pthread.dylib", inApp: false),
                SentryEventFrame(function: nil, filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(function: nil, filename: nil, package: "iCube", inApp: true),
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_c.dylib", inApp: false),
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_kernel.dylib", inApp: false)
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops mx_disk_write_exception tagged emulating:true (ICUBE-BC)")
    func dropsEmulatingTaggedDiskWriteException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_disk_write_exception",
            exceptionValue: "MXDiskWriteException totalWritesCaused:4,353.837 MB",
            exceptionType: "MXDiskWriteException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: ["emulating": "true"],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_c.dylib", inApp: false)
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Keeps mx_disk_write_exception that runs through PV app code")
    func keepsAppCodeDiskWriteException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_disk_write_exception",
            exceptionValue: "MXDiskWriteException totalWritesCaused:2,048.000 MB",
            exceptionType: "MXDiskWriteException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_c.dylib", inApp: false),
                SentryEventFrame(function: nil, filename: nil, package: "PVLibrary", inApp: false),
                SentryEventFrame(function: nil, filename: nil, package: "iCube", inApp: true)
            ]
        )
        #expect(SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Keeps system-only mx_disk_write_exception with no emulator-host frame")
    func keepsSystemOnlyDiskWriteException() {
        let snapshot = SentryEventSnapshot(
            mechanismType: "mx_disk_write_exception",
            exceptionValue: "MXDiskWriteException totalWritesCaused:2,048.000 MB",
            exceptionType: "MXDiskWriteException",
            level: "warning",
            transaction: nil,
            requestURL: nil,
            title: nil,
            tags: [:],
            frames: [
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_c.dylib", inApp: false),
                SentryEventFrame(function: nil, filename: nil, package: "libsystem_kernel.dylib", inApp: false)
            ]
        )
        #expect(SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops intentional ROM loadFile IO on main thread")
    func dropsROMLoadFileIO() {
        let lookup = SentryEventFilter.isKnownROMExtension
        SentryEventFilter.isKnownROMExtension = { $0 == "z64" }
        defer { SentryEventFilter.isKnownROMExtension = lookup }
        let snapshot = SentryEventSnapshot(
            mechanismType: nil,
            exceptionValue: "Legend of Zelda, The - Ocarina of Time (U) (V1.2) [!].z64",
            exceptionType: "File IO on Main Thread",
            level: "info",
            transaction: "PVEmulatorViewController",
            requestURL: nil,
            title: "File IO on Main Thread",
            tags: [:],
            frames: [
                SentryEventFrame(function: "loadFile(atPath:)", filename: "PVEmulatorViewController.swift", package: nil, inApp: true)
            ]
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops degraded UI performance cold-start info")
    func dropsColdStartPerfInfo() {
        let snapshot = SentryEventSnapshot(
            mechanismType: nil,
            exceptionValue: "The application experiences a significant delay during cold start, primarily driven by the Pre Runtime Init phase",
            exceptionType: nil,
            level: "info",
            transaction: nil,
            requestURL: nil,
            title: "Degraded UI Performance",
            tags: [:],
            frames: []
        )
        #expect(!SentryEventFilter.shouldReport(snapshot))
    }

    @Test("Drops symbolicated Dolphin RangeSizeSet CPU exception from iCube (ICUBE-13Y)")
    func dropsSymbolicatedRangeSizeSetCPUException() {
        let frames = [
            SentryEventFrame(function: "thread_start", filename: nil, package: "libsystem_pthread.dylib", inApp: false),
            SentryEventFrame(function: "Core::EmuThread", filename: "Core.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "Core::CpuThread", filename: "Core.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "CPU::CPUManager::Run", filename: "CPU.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "PowerPC::PowerPCManager::RunLoop", filename: "PowerPC.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "CachedInterpreter::Run", filename: "CachedInterpreter.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "Common::RangeSizeSet<T>::erase", filename: "RangeSizeSet.h", package: "iCube", inApp: true)
        ]
        let tagVariants: [[String: String]] = [["emulating": "true"], [:]]
        for tags in tagVariants {
            let snapshot = SentryEventSnapshot(
                mechanismType: "mx_cpu_exception",
                exceptionValue: "MXCPUException totalCPUTime:90 sec totalSampledTime:171.65 sec",
                exceptionType: "MXCPUException",
                level: "warning",
                transaction: nil,
                requestURL: nil,
                title: nil,
                tags: tags,
                frames: frames
            )
            #expect(!SentryEventFilter.shouldReport(snapshot))
        }
    }

    @Test("Drops Dolphin CachedInterpreter block-link CPU exception from iCube (ICUBE-12R)")
    func dropsCachedInterpreterLinkBlockCPUException() {
        let frames = [
            SentryEventFrame(function: "thread_start", filename: nil, package: "libsystem_pthread.dylib", inApp: false),
            SentryEventFrame(function: "Core::EmuThread", filename: "Core.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "Core::CpuThread", filename: "Core.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "CPU::CPUManager::Run", filename: "CPU.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "PowerPC::PowerPCManager::RunLoop", filename: "PowerPC.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "CachedInterpreter::Run", filename: "CachedInterpreter.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "CachedInterpreter::LinkBlock<T>", filename: "CachedInterpreter.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "CachedInterpreter::InterpretChained<T>", filename: "CachedInterpreter.cpp", package: "iCube", inApp: true)
        ]
        let tagVariants: [[String: String]] = [["emulating": "true", "jit": "none"], [:]]
        for tags in tagVariants {
            let snapshot = SentryEventSnapshot(
                mechanismType: "mx_cpu_exception",
                exceptionValue: "MXCPUException totalCPUTime:90 sec totalSampledTime:150.03 sec",
                exceptionType: "MXCPUException",
                level: "warning",
                transaction: nil,
                requestURL: nil,
                title: nil,
                tags: tags,
                frames: frames
            )
            #expect(!SentryEventFilter.shouldReport(snapshot))
        }
    }

    @Test("Drops Dolphin CachedInterpreterIR specialized-op CPU exception from iCube (ICUBE-16Z)")
    func dropsCachedInterpreterIRSpecializedCPUException() {
        let frames = [
            SentryEventFrame(function: "thread_start", filename: nil, package: "libsystem_pthread.dylib", inApp: false),
            SentryEventFrame(function: "Core::EmuThread", filename: "Core.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "Core::CpuThread", filename: "Core.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "CPU::CPUManager::Run", filename: "CPU.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "PowerPC::PowerPCManager::RunLoop", filename: "PowerPC.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "CachedInterpreterIR::Run", filename: "CachedInterpreterIR.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "CachedInterpreterIR::ExecuteOneBlock", filename: "CachedInterpreterIR.cpp", package: "iCube", inApp: true),
            SentryEventFrame(function: "CachedInterpreterIR::Specialized<T>", filename: "CachedInterpreterIR.cpp", package: "iCube", inApp: true)
        ]
        let tagVariants: [[String: String]] = [["emulating": "true", "jit": "none"], [:]]
        for tags in tagVariants {
            let snapshot = SentryEventSnapshot(
                mechanismType: "mx_cpu_exception",
                exceptionValue: "MXCPUException totalCPUTime:90.009 sec totalSampledTime:144.579 sec",
                exceptionType: "MXCPUException",
                level: "warning",
                transaction: nil,
                requestURL: nil,
                title: nil,
                tags: tags,
                frames: frames
            )
            #expect(!SentryEventFilter.shouldReport(snapshot))
        }
    }

    @Test("Drops Dolphin interpreter NI_madd_msub CPU exception from iCube (ICUBE-3T)")
    func dropsInterpreterMaddMsubCPUException() {
        let frames = [
            SentryEventFrame(function: "thread_start", filename: nil, package: "libsystem_pthread.dylib", inApp: false),
            SentryEventFrame(function: "NI_madd_msub<T>", filename: nil, package: "iCube", inApp: true)
        ]
        let tagVariants: [[String: String]] = [["emulating": "true", "jit": "none"], [:]]
        for tags in tagVariants {
            let snapshot = SentryEventSnapshot(
                mechanismType: "mx_cpu_exception",
                exceptionValue: "MXCPUException totalCPUTime:90.003 sec totalSampledTime:106.574 sec",
                exceptionType: "MXCPUException",
                level: "warning",
                transaction: "EmuContainerViewController",
                requestURL: nil,
                title: nil,
                tags: tags,
                frames: frames
            )
            #expect(!SentryEventFilter.shouldReport(snapshot))
        }
    }
}

extension SentryEventFilterTests {
    // Keep each stack free of unrelated matches such as thread_start and PowerPC::.
    @Test("MetricKit CPU samples and fatal crashes on the same stack", arguments: [
        ("ICUBE-171", "QuartzCore", false, ["CAImageQueueDidComposite", "layer_composited"]),
        ("ICUBE-16Z", "iCube", true, ["CachedInterpreterIR::Specialized<T>"]),
        ("ICUBE-12K", "iCube", true, ["CachedInterpreter::InterpretDirect<T>", "Interpreter::ps_madds0"]),
        ("ICUBE-12E", "iCube", true, ["CachedInterpreter::MicroOpHandlers::MEM_LHZ<T>", "(anonymous namespace)::CI_MicroMemAccess<T>"])
    ])
    func metricKitCPUAndCrashReporting(ticket: String, binary: String, inApp: Bool, functions: [String]) {
        let frames = functions.map {
            SentryEventFrame(function: $0, filename: nil, package: binary, inApp: inApp)
        }
        let tagVariants: [[String: String]] = [[:], ["emulating": "true", "jit": "none"]]
        for tags in tagVariants {
            let cpu = SentryEventSnapshot(
                mechanismType: "mx_cpu_exception",
                exceptionValue: "MXCPUException totalCPUTime:90 sec",
                exceptionType: "MXCPUException",
                level: "warning",
                transaction: nil,
                requestURL: nil,
                title: nil,
                tags: tags,
                frames: frames
            )
            #expect(!SentryEventFilter.shouldReport(cpu), "\(ticket)")

            let crash = SentryEventSnapshot(
                mechanismType: "mach",
                exceptionValue: "EXC_BAD_ACCESS",
                exceptionType: "EXC_BAD_ACCESS",
                level: "fatal",
                transaction: nil,
                requestURL: nil,
                title: nil,
                tags: tags,
                frames: frames
            )
            #expect(SentryEventFilter.shouldReport(crash), "\(ticket)")
        }
    }
}
