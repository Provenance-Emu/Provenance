#if os(iOS)
import SwiftUI
import PVUIBase

struct LibraryShortcutSettings: View {
    var body: some View {
        List {
            Section {
                ForEach(LibraryShortcutButton.allCases, id: \.self) { button in
                    ShortcutRow(button: button)
                }
            } footer: {
                Text("Start focuses the library header. Move left or right, press A to choose, or B or Down to return to games. Options opens the side menu and Y opens search.")
            }
            Button("Restore Defaults") {
                for button in LibraryShortcutButton.allCases {
                    UserDefaults.standard.removeObject(forKey: button.key)
                }
            }
            .controllerButtonStyle(.plain)
        }
        .navigationTitle("Library Shortcuts")
    }

    private struct ShortcutRow: View {
        let button: LibraryShortcutButton
        @AppStorage private var value: String

        init(button: LibraryShortcutButton) {
            self.button = button
            _value = AppStorage(wrappedValue: button.defaultAction.rawValue, button.key)
        }

        var body: some View {
            ControllerNavigationLink {
                List(LibraryShortcut.allCases, id: \.self) { action in
                    Button {
                        value = action.rawValue
                    } label: {
                        HStack {
                            Text(action.title)
                            Spacer()
                            if value == action.rawValue {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .controllerButtonStyle(.plain)
                }
                .navigationTitle(button.title)
            } label: {
                HStack {
                    Text(button.title)
                    Spacer()
                    Text((LibraryShortcut(rawValue: value) ?? button.defaultAction).title).foregroundStyle(.secondary)
                }
            }
        }
    }
}
#endif
