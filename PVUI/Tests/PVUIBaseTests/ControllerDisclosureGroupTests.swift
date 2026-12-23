#if os(iOS) || os(tvOS)
import SwiftUI
import Testing
import UIKit
@testable import PVUIBase

@MainActor
struct ControllerDisclosureGroupTests {
    @Test func disclosureLayout() async throws {
        let label = UIView()
        let content = UIView()
        let group = ControllerDisclosureGroup {
            Marker(view: content).frame(height: 80)
        } label: {
            Marker(view: label).frame(height: 32)
        }
        .transaction { $0.disablesAnimations = true }
        let host = UIHostingController(rootView: group)
        let view = try #require(host.view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        view.layoutIfNeeded()
        #if os(iOS)
        let anchor = try #require(toggle(in: view))
        #expect(!content.isDescendant(of: view))
        for expanded in [true, false] {
            anchor.action()
            // SwiftUI installs and removes the represented view on a later render pass.
            for _ in 0..<100 {
                view.layoutIfNeeded()
                if content.isDescendant(of: view) == expanded { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(content.isDescendant(of: view) == expanded)
        }
        #else
        #expect(label.isDescendant(of: view))
        #expect(content.isDescendant(of: view))
        #expect(label.convert(label.bounds, to: view).maxY <= content.convert(content.bounds, to: view).minY)
        #endif
    }

    #if os(iOS)
    private func toggle(in view: UIView) -> ControllerFocusAnchorView? {
        if let anchor = view as? ControllerFocusAnchorView { return anchor }
        for child in view.subviews {
            if let anchor = toggle(in: child) { return anchor }
        }
        return nil
    }
    #endif

    private struct Marker: UIViewRepresentable {
        let view: UIView
        func makeUIView(context: Context) -> UIView { view }
        func updateUIView(_ uiView: UIView, context: Context) {}
    }
}
#endif
