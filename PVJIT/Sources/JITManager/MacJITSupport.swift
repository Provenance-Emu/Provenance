//
//  MacJITSupport.swift
//  PVJIT
//
//  JIT on macOS: Mac Catalyst and native Mac builds.
//

import Foundation
import DebuggerUtils

/// How a Provenance process running on macOS gets JIT.
///
/// iOS needs a debugger, a helper (StikDebug, AltJIT, TrollStore) or the iOS 26
/// entitlement before a process may execute memory it wrote. macOS does not: a
/// process may map its own executable memory. The only gate is the hardened runtime,
/// which a Mac App Store or TestFlight build always has:
///
/// - `com.apple.security.cs.allow-unsigned-executable-memory` lets a core keep a
///   writable alias of an executable region (the dual mapping the cores use when
///   ``DOLJitManager/isWXEnforced`` is true). iFly measured that `allow-jit` alone
///   gets such a process killed on the first call into the region, because a
///   `MAP_JIT` region cannot be remapped (iFly `docs/dev/claude-patterns.md`, 2026-11-15).
/// - `com.apple.security.cs.allow-jit` covers cores that use `MAP_JIT` with
///   `pthread_jit_write_protect_np` instead.
///
/// The app ships both. Without the hardened runtime (a local unsigned or ad-hoc
/// build) neither is needed.
public enum MacJITSupport {
    /// Hardened-runtime entitlement for `MAP_JIT` memory toggled with `pthread_jit_write_protect_np`.
    public static let allowJITEntitlement = "com.apple.security.cs.allow-jit"
    /// Hardened-runtime entitlement for a writable alias of executable memory: the cores' dual-mapped code region needs it.
    public static let allowUnsignedExecutableMemoryEntitlement = "com.apple.security.cs.allow-unsigned-executable-memory"

    /// The facts the decision is made from.
    public struct Inputs: Sendable, Equatable {
        /// The process runs under the hardened runtime (`CS_RUNTIME`), as Mac App Store and TestFlight builds do.
        public var hardenedRuntime: Bool
        /// The process is signed with ``MacJITSupport/allowJITEntitlement``.
        public var allowJIT: Bool
        /// The process is signed with ``MacJITSupport/allowUnsignedExecutableMemoryEntitlement``.
        public var allowUnsignedExecutableMemory: Bool
        /// The cores keep a writable alias of their code region (``DOLJitManager/isWXEnforced``):
        /// true in Catalyst on macOS 26 and later, false in a native Mac build, which uses `MAP_JIT`.
        public var dualMapsCode: Bool

        /// Builds the inputs from explicit values, for tests and for ``MacJITSupport/currentInputs()``.
        public init(hardenedRuntime: Bool, allowJIT: Bool, allowUnsignedExecutableMemory: Bool, dualMapsCode: Bool = true) {
            self.hardenedRuntime = hardenedRuntime
            self.allowJIT = allowJIT
            self.allowUnsignedExecutableMemory = allowUnsignedExecutableMemory
            self.dualMapsCode = dualMapsCode
        }
    }

    /// Pure decision: can a core run JIT code in this process?
    ///
    /// Under the hardened runtime, cores that dual-map their code region need
    /// `allow-unsigned-executable-memory`, because `allow-jit` alone does not survive that
    /// (see the type's notes). Cores that use `MAP_JIT` directly need either entitlement.
    public static func canUseJIT(_ inputs: Inputs) -> Bool {
        guard inputs.hardenedRuntime else { return true }
        if inputs.dualMapsCode {
            return inputs.allowUnsignedExecutableMemory
        }
        return inputs.allowUnsignedExecutableMemory || inputs.allowJIT
    }

    /// Why ``canUseJIT(_:)`` said no, for logs and the JIT status screen. `nil` when it said yes.
    public static func refusalReason(_ inputs: Inputs) -> String? {
        guard !canUseJIT(inputs) else { return nil }
        if inputs.allowJIT {
            return "This Mac build has the hardened runtime and allow-jit, but not "
                + "\(allowUnsignedExecutableMemoryEntitlement), which the cores' JIT needs on macOS."
        }
        return "This Mac build has the hardened runtime without the JIT entitlements "
            + "(\(allowJITEntitlement), \(allowUnsignedExecutableMemoryEntitlement))."
    }

    /// Reads the running process. Only meaningful in a Mac Catalyst or native macOS build;
    /// an iPhone or iPad app on an Apple silicon Mac ("Designed for iPad") gets JIT the iOS way.
    ///
    /// Fails closed: when `csops` can't report the runtime flags, the process is treated as
    /// hardened, so JIT then depends on the entitlement being present.
    public static func currentInputs() -> Inputs {
        Inputs(
            hardenedRuntime: ProcessHardenedRuntimeState() != 0,
            allowJIT: processEntitlement(allowJITEntitlement),
            allowUnsignedExecutableMemory: processEntitlement(allowUnsignedExecutableMemoryEntitlement),
            dualMapsCode: DOLJitManager.isWXEnforced
        )
    }

    /// Asks the kernel through `SecTask`, which works in Catalyst and native Mac processes and
    /// has none of the iOS signature parser's side effects (it reports iOS-only code-directory
    /// flags as JIT errors). Falls back to that parser only where `SecTask` is missing.
    private static func processEntitlement(_ key: String) -> Bool {
        switch ProcessBooleanEntitlement(key) {
        case 1: return true
        case 0: return false
        default: return HasBooleanEntitlement(key)
        }
    }
}
