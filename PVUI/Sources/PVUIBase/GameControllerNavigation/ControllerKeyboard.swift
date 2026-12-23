#if os(iOS)
import SwiftUI
import UIKit

/// A keyboard a game controller can type on. iOS gives controllers no text entry, so a text
/// field the cursor presses opens this in a sheet; its keys are ordinary buttons, which the
/// cursor moves over like any others. X deletes, Y types a space, B closes.
struct ControllerKeyboardView: View {
    @ObservedObject var model: ControllerKeyboardModel
    let onDone: () -> Void

    @State private var uppercase = false
    @State private var symbols = false

    static func rows(uppercase: Bool, symbols: Bool) -> [String] {
        if symbols {
            return ["!@#$%^&*()", "-_=+[]{}", #":;'"\|~`"#, ".,/?<>"]
        }
        let rows = ["1234567890", "qwertyuiop", "asdfghjkl", "zxcvbnm"]
        return uppercase ? rows.map { $0.uppercased() } : rows
    }

    private static let keySpacing: CGFloat = 5
    private static let keyHeight: CGFloat = 42

    var body: some View {
        VStack(spacing: 10) {
            Text(model.displayText)
                .font(.body.monospaced())
                .foregroundStyle(model.text.isEmpty ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .frame(height: Self.keyHeight)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            ForEach(Self.rows(uppercase: uppercase, symbols: symbols), id: \.self) { row in
                HStack(spacing: Self.keySpacing) {
                    ForEach(Array(row), id: \.self) { character in
                        key(String(character)) { model.insert(String(character)) }
                    }
                }
            }
            HStack(spacing: Self.keySpacing) {
                if !symbols {
                    key(uppercase ? "abc" : "ABC") { uppercase.toggle() }
                }
                key(symbols ? (uppercase ? "ABC" : "abc") : "#+=") { symbols.toggle() }
                key("Space  Ⓨ") { model.insert(" ") }
                key("Delete  Ⓧ") { model.deleteBackward() }
                key("Done", action: onDone)
            }
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func key(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .frame(height: Self.keyHeight)
                .background(.tertiary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .controllerButtonStyle(.plain)
    }
}

/// Types into a text field that is not the first responder, and tells it so: SwiftUI's
/// fields update their binding from `editingChanged`.
@MainActor
final class ControllerKeyboardModel: ObservableObject {
    @Published private(set) var text: String
    private let placeholder: String

    var displayText: String {
        guard !text.isEmpty else { return placeholder }
        guard field?.isSecureTextEntry == false else { return String(repeating: "•", count: text.count) }
        return text
    }
    private weak var field: UITextField?

    init(field: UITextField) {
        self.field = field
        text = field.text ?? ""
        placeholder = field.placeholder ?? ""
    }

    func insert(_ string: String) { set(text + string) }

    func deleteBackward() {
        guard !text.isEmpty else { return }
        set(String(text.dropLast()))
    }

    private func set(_ newText: String) {
        text = newText
        guard let field else { return }
        field.text = newText
        field.sendActions(for: .editingChanged)
        NotificationCenter.default.post(name: UITextField.textDidChangeNotification, object: field)
    }
}

extension ControllerFocusEngine {
    /// Opens the controller keyboard for `field` over `presenter`.
    func presentKeyboard(for field: UITextField, from presenter: UIViewController) -> ControllerKeyboardModel {
        let model = ControllerKeyboardModel(field: field)
        weak var host: UIViewController?
        let keyboard = ControllerKeyboardView(model: model) { host?.dismiss(animated: true) }
        let controller = UIHostingController(rootView: keyboard)
        if let sheet = controller.sheetPresentationController {
            sheet.detents = [.medium()]
            sheet.prefersGrabberVisible = true
        }
        host = controller
        presenter.present(controller, animated: true)
        return model
    }
}
#endif
