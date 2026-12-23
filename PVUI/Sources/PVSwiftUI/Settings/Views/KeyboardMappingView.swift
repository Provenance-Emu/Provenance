#if !os(tvOS)
import GamepadKit
import PVUIBase
import SwiftUI

public struct KeyboardMappingView: View {
    public init() {}

    public var body: some View {
        KeyboardMappingEditor(current: KeyboardControllerMap.current) { overrides in
            KeyboardControllerMap.standard.applying(overrides).save()
            PVControllerManager.shared.rebuildKeyboardController()
        }
    }
}
#endif
