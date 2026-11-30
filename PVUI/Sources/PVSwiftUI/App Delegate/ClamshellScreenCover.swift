#if os(iOS) && !targetEnvironment(macCatalyst)
import Combine
import GameController
import GamepadKit
import SkinKitBezelsUI
import SwiftUI
import UIKit

private enum ClamshellDockPreferences {
    static let modeKey = "clamshellDock.mode"
    static let heightKey = "clamshellDock.coverMillimetres"
    static let heightRange: ClosedRange<Double> = 20 ... 110

    static var controllerNames: [String?] { GCController.controllers().map(\.vendorName) }

    static func height(_ stored: Double) -> Double {
        guard stored > 0 else { return 0 }
        return min(max(stored, heightRange.lowerBound), heightRange.upperBound)
    }
}

/// Tells SkinKit's `ControllerClearance` how much of the screen a clamshell controller covers. It keeps the
/// app's windows above the covered strip in portrait, so presented content clears the controller too, and
/// draws the strip itself.
@MainActor
final class ClamshellScreenCover {
    static let shared = ClamshellScreenCover()

    private var subscriptions = Set<AnyCancellable>()

    private init() {}

    func start() {
        guard UIDevice.current.userInterfaceIdiom == .phone, subscriptions.isEmpty else { return }

        let center = NotificationCenter.default
        for name in [
            .GCControllerDidConnect, .GCControllerDidDisconnect,
            UIScene.didActivateNotification, UserDefaults.didChangeNotification
        ] {
            center.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
                .store(in: &subscriptions)
        }
        ControllerClearance.shared.tint = .accentColor
        ControllerClearance.shared.start()
        refresh()
    }

    private func refresh() {
        let defaults = UserDefaults.standard
        let mode = defaults.string(forKey: ClamshellDockPreferences.modeKey)
            .flatMap(ClamshellDockMode.init(rawValue:)) ?? .automatic
        let height = ClamshellDockPreferences.height(defaults.double(forKey: ClamshellDockPreferences.heightKey))
        let cover = ClamshellDockCatalog.coverPoints(
            mode: mode, storedMillimetres: height, controllerNames: ClamshellDockPreferences.controllerNames
        )
        ControllerClearance.shared.setCover(points: CGFloat(cover))
    }
}

struct ClamshellDockSettingsRows: View {
    @AppStorage(ClamshellDockPreferences.modeKey) private var mode = ClamshellDockMode.automatic
    @AppStorage(ClamshellDockPreferences.heightKey) private var storedHeight = 0.0
    @State private var controllerNames = ClamshellDockPreferences.controllerNames

    private var shownHeight: Double {
        let height = ClamshellDockPreferences.height(storedHeight)
        if height > 0 { return height }
        return controllerNames.lazy.compactMap { ClamshellDockCatalog.entry(forControllerNamed: $0) }
            .first?.coverMillimetres ?? ClamshellDockCatalog.defaultCoverMillimetres
    }

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .phone {
            Group {
                Picker("Controller Covers Screen", selection: $mode) {
                    Text("Automatic").tag(ClamshellDockMode.automatic)
                    Text("Always").tag(ClamshellDockMode.always)
                    Text("Off").tag(ClamshellDockMode.off)
                }
                if mode != .off {
                    Stepper(
                        "Covered Height: \(Int(shownHeight)) mm",
                        value: Binding(get: { shownHeight }, set: { storedHeight = $0 }),
                        in: ClamshellDockPreferences.heightRange,
                        step: 2
                    )
                    ControllerClearanceStylePicker()
                }
                Text("Keeps the app above the controller in portrait. Automatic applies to recognized clamshell controllers.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .onAppear { controllerNames = ClamshellDockPreferences.controllerNames }
            .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidConnect)
                .merge(with: NotificationCenter.default.publisher(for: .GCControllerDidDisconnect))
                .receive(on: DispatchQueue.main)) { _ in
                    controllerNames = ClamshellDockPreferences.controllerNames
                }
        }
    }
}
#endif
