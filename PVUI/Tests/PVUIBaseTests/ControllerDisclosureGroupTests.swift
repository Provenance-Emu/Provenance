#if os(iOS) || os(tvOS)
import SwiftUI
import Testing
import UIKit
@testable import PVUIBase

@MainActor
struct ControllerDisclosureGroupTests {
    @Test func disclosureLayout() throws {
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
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
        view.layoutIfNeeded()
        #if os(iOS)
        let anchor = try #require(toggle(in: view))
        let collapsed = host.sizeThatFits(in: view.bounds.size)
        anchor.action()
        let expanded = host.sizeThatFits(in: view.bounds.size)
        #expect(expanded.height > collapsed.height)
        anchor.action()
        #expect(host.sizeThatFits(in: view.bounds.size).height == collapsed.height)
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
