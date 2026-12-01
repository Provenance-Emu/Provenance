#if os(iOS)
import Foundation

/// Presents one RetroArch export request at a time after the app has booted.
public struct RetroArchExportQueue {
    /// The request bound to the app's export sheet.
    public private(set) var active: RetroArchExportLink?

    private var pending: [RetroArchExportLink] = []
    private var isDismissing = false

    /// Creates an empty queue for the app.
    public init() {}

    /// Queues a recognized URL while the feature is enabled. Presents it immediately if the app and sheet are ready.
    @discardableResult
    public mutating func enqueue(_ url: URL, enabled: Bool, ready: Bool) -> Bool {
        guard enabled, let link = RetroArchExportLink(url: url) else { return false }
        pending.append(link)
        if ready { advance(enabled: enabled) }
        return true
    }

    /// Presents the next waiting request if the sheet is free. Call when boot completes.
    public mutating func advance(enabled: Bool) {
        guard enabled else {
            pending.removeAll()
            return
        }
        guard active == nil, !isDismissing, !pending.isEmpty else { return }
        active = pending.removeFirst()
    }

    /// Clears the sheet binding but keeps new presentations paused until dismissal completes.
    public mutating func beginDismissal() {
        guard active != nil else { return }
        active = nil
        isDismissing = true
    }

    /// Resumes presentation after the sheet finishes dismissing.
    public mutating func finishDismissal(enabled: Bool) {
        active = nil
        isDismissing = false
        advance(enabled: enabled)
    }
}
#endif
