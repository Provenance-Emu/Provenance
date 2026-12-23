import Defaults
import GamepadKit
import PVSettings

// Keep PVUIBase's public names for the HUD, key presses and downstream clients.
public typealias KeyboardControllerAction = GamepadKit.KeyboardControllerAction
public typealias KeyboardControllerMap = GamepadKit.KeyboardControllerMap

public extension KeyboardControllerMap {
    static var current: Self {
        standard.applying(Defaults[.keyboardControllerBindings])
    }

    func save() {
        Defaults[.keyboardControllerBindings] = overrides(relativeTo: .standard)
    }
}
