import PVUIBase
import SwiftUI

#if os(iOS)
import PVFeatureFlags
import UIKit

/// Tracks the window containing the observing library, including when SwiftUI moves it.
private final class LibraryKeyboardWindow {
    weak var view: UIView?
}

private struct LibraryKeyboardWindowReader: UIViewRepresentable {
    let target: LibraryKeyboardWindow

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        target.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

private struct LibraryKeyboardShortcuts: ViewModifier {
    let action: (LibraryKeyboardCommand?) -> Void
    @State private var target = LibraryKeyboardWindow()

    func body(content: Content) -> some View {
        content
            .background(LibraryKeyboardWindowReader(target: target).allowsHitTesting(false))
            .onReceive(NotificationCenter.default.publisher(for: .pvLibraryKeyboardCommand)) { note in
                guard PVFeatureFlags.shared[.libraryKeyboardShortcuts],
                      let request = note.object as? LibraryKeyboardRequest,
                      target.view?.window === request.window else { return }
                action(request.command)
            }
    }
}
#endif

extension View {
    /// Receives library shortcuts for this view's own window. Nil requests Find.
    func onLibraryKeyboardShortcut(_ action: @escaping (LibraryKeyboardCommand?) -> Void) -> some View {
        #if os(iOS)
        modifier(LibraryKeyboardShortcuts(action: action))
        #else
        self
        #endif
    }
}
