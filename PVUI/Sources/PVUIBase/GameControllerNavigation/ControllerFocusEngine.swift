import SwiftUI
#if os(iOS)
import Combine
import UIKit

/// A controller cursor for every presented screen that has none of its own.
///
/// iOS has no focus engine for game controllers, and the screens that are navigable (library,
/// alerts, pause menu, Network Play) each carry a hand-built cursor. Everything else presented
/// over them (settings, the game menu, pickers, any `List` or `Form` in a sheet) was touch-only.
///
/// This engine serves those screens without per-screen code. SwiftUI's `List` and `Form` are a
/// `UICollectionView`, its toggles, text fields and bar buttons are UIKit controls, and a `Menu`
/// opens a collection view of its items; all of them can be found, framed and activated through
/// public UIKit API. A SwiftUI `Button` outside a list has no view of its own, so it opts in
/// with `.controllerFocusable(action:)`.
///
/// It acts only on the topmost presented view controller, and stands down while a screen with
/// its own cursor is up (`.bespokeControllerNavigation()`), an alert answers the pad
/// (`GamepadManager.isModalAlertPresented`), or the game itself is on top.
@MainActor
public final class ControllerFocusEngine {
    public static let shared = ControllerFocusEngine()

    private var cancellable: AnyCancellable?
    private weak var scope: UIView?
    private weak var focused: UIView?
    private var focusedRow: IndexPath?
    private let ring = ControllerFocusRingView()
    /// The controller keyboard that is up, if any; X and Y are its shortcuts.
    private weak var keyboard: ControllerKeyboardModel?
    private var displayLink: OwnedDisplayLink?

    private init() {}

    /// Starts listening. Safe to call more than once.
    public func start() {
        guard cancellable == nil else { return }
        cancellable = GamepadManager.shared.eventPublisher
            // A dismissing alert may already be gone when the scheduled event arrives.
            .filter { _ in !GamepadManager.shared.isModalAlertPresented }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
            }
    }

    /// True while a sheet, cover, alert or menu is over the app's root screen. The library
    /// under it must not answer the pad then, whoever presented it.
    public static var isAnythingPresented: Bool {
        guard let window = keyWindow else { return false }
        return topController(in: window) !== window.rootViewController || openMenu(in: window) != nil
    }

    // MARK: Events

    private func handle(_ event: GamepadEvent) {
        guard GamepadManager.shared.isNavigationInputAvailable,
              !GamepadManager.shared.isModalAlertPresented,
              let window = Self.keyWindow else {
            clearFocus()
            return
        }
        guard let scope = currentScope(in: window) else {
            clearFocus()
            // On the library, Y types into its filter field.
            if case .buttonY(true) = event { openLibraryFilterKeyboard(in: window) }
            return
        }
        if scope !== self.scope {
            self.scope = scope
            focused = nil
        }
        switch event {
        case .verticalNavigation(let value, true):
            move(value < 0 ? .down : .up, in: scope, window: window)
        case .horizontalNavigation(let value, true):
            let direction: ControllerCursorDirection = value > 0 ? .right : .left
            if !adjust(direction) { move(direction, in: scope, window: window) }
        case .buttonPress(true):
            activate(in: scope, window: window)
        case .buttonB(true):
            goBack(window: window)
        case .buttonX(true):
            keyboard?.deleteBackward()
        case .buttonY(true):
            keyboard?.insert(" ")
        default:
            break
        }
    }

    /// The library is the root screen and moves its own cursor; its filter field is the one
    /// text field there.
    private func openLibraryFilterKeyboard(in window: UIWindow) {
        guard let root = window.rootViewController, Self.topController(in: window) === root,
              AppState.shared.emulationUIState.currentGame == nil,
              let field = Self.firstDescendant(of: root.view, where: { view in
                  guard let field = view as? UITextField, !field.isHidden, field.isEnabled else { return false }
                  return window.bounds.intersects(field.convert(field.bounds, to: window))
              }) as? UITextField else { return }
        keyboard = presentKeyboard(for: field, from: root)
    }

    // MARK: Scope

    private static var keyWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows).first(where: \.isKeyWindow)
    }

    private static func topController(in window: UIWindow) -> UIViewController? {
        var top = window.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    /// The view the cursor may move in: an open menu, else the topmost presented controller.
    /// Nil when nothing is presented (the library has its own cursor) or the game is on top.
    private func currentScope(in window: UIWindow) -> UIView? {
        if let menu = Self.openMenu(in: window) { return menu }
        guard let top = Self.topController(in: window), top !== window.rootViewController,
              !(top is PVEmulatorViewController), !(top is UIAlertController),
              Self.firstDescendant(of: top.view, where: { $0 is ControllerFocusBespokeMarkerView }) == nil else { return nil }
        return top.view
    }

    /// A `Menu` or context menu draws in a container above every controller's view.
    private static func openMenu(in window: UIWindow) -> UIView? {
        window.subviews.last { String(describing: type(of: $0)).contains("ContextMenuContainerView") && !$0.isHidden }
    }

    // MARK: Items

    struct Item {
        let view: UIView
        let frame: CGRect
    }

    static func items(in scope: UIView, window: UIWindow) -> [Item] {
        var found: [UIView] = []
        collect(from: scope, into: &found)
        return found.compactMap { view in
            guard let frame = visibleFrame(of: view, in: scope, window: window) else { return nil }
            return Item(view: view, frame: frame)
        }
    }

    private static func visibleFrame(of view: UIView, in scope: UIView, window: UIWindow) -> CGRect? {
        let frame = view.convert(view.bounds, to: window)
        var shown = frame.intersection(scope.convert(scope.bounds, to: window)).intersection(window.bounds)
        var ancestor = view.superview
        while let parent = ancestor, parent !== scope {
            if parent.clipsToBounds { shown = shown.intersection(parent.convert(parent.bounds, to: window)) }
            ancestor = parent.superview
        }
        // Keep narrow icons reachable, but reject clipped slivers of larger controls.
        guard !shown.isEmpty, shown.height >= min(frame.height, 28) * 0.6,
              shown.width >= min(frame.width, 20) else { return nil }
        return frame
    }

    private static func rowPath(for view: UIView) -> IndexPath? {
        var current: UIView? = view
        while let candidate = current {
            if let cell = candidate as? UITableViewCell {
                return enclosing(UITableView.self, of: cell)?.indexPath(for: cell)
            }
            if let cell = candidate as? UICollectionViewCell {
                return enclosing(UICollectionView.self, of: cell)?.indexPath(for: cell)
            }
            current = candidate.superview
        }
        return nil
    }

    static func collect(from view: UIView, into found: inout [UIView]) {
        for subview in view.subviews where !subview.isHidden && subview.alpha > 0.01 {
            if let anchor = subview as? ControllerFocusAnchorView {
                if anchor.isEnabled { found.append(anchor) }
            } else if Self.isRow(subview) {
                guard subview.isUserInteractionEnabled else { continue }
                // A composite row needs a cursor stop for each action. Plain navigation
                // links still rely on the list delegate to activate the cell.
                let start = found.count
                collect(from: subview, into: &found)
                if found.count == start, Self.isActionable(row: subview) { found.append(subview) }
            } else if let control = subview as? UIControl {
                if control.isEnabled, control.isUserInteractionEnabled { found.append(control) }
            } else {
                collect(from: subview, into: &found)
            }
        }
    }

    /// A list row: a cell that holds no list of its own (a paging `TabView` is cells too).
    private static func isRow(_ view: UIView) -> Bool {
        guard view is UICollectionViewCell || view is UITableViewCell else { return false }
        return firstDescendant(of: view) { $0 is UICollectionView || $0 is UITableView } == nil
    }

    /// Only fall back to row selection when the row has no embedded controls.
    private static func isActionable(row: UIView) -> Bool {
        if firstDescendant(of: row, where: { $0 is ControllerFocusAnchorView || $0 is UIControl }) != nil { return false }
        if let cell = row as? UITableViewCell {
            guard let table = enclosing(UITableView.self, of: cell), let path = table.indexPath(for: cell) else { return false }
            return canSelectRow(at: path, in: table)
        }
        guard let cell = row as? UICollectionViewCell else { return false }
        guard let list = enclosing(UICollectionView.self, of: cell), let indexPath = list.indexPath(for: cell) else { return false }
        return list.delegate?.collectionView?(list, shouldHighlightItemAt: indexPath) ?? true
    }

    private static func firstDescendant(of view: UIView, where matches: (UIView) -> Bool) -> UIView? {
        for subview in view.subviews {
            if matches(subview) { return subview }
            if let match = firstDescendant(of: subview, where: matches) { return match }
        }
        return nil
    }

    private static func control<Control: UIControl>(_ type: Control.Type, in view: UIView) -> Control? {
        if let control = view as? Control { return control }
        return firstDescendant(of: view) { $0 is Control && !$0.isHidden } as? Control
    }

    // MARK: Moving

    private func move(_ direction: ControllerCursorDirection, in scope: UIView, window: UIWindow) {
        let candidates = Self.items(in: scope, window: window)
        guard let current = focused, current.window != nil,
              let origin = candidates.first(where: { $0.view === current })?.frame
                ?? Optional(current.convert(current.bounds, to: nil)) else {
            // First press: start on the first thing in the content, not on a bar button.
            let content = candidates.filter { Self.enclosing(UIScrollView.self, of: $0.view) != nil && !($0.view is UITextField) }
            let start = (content.isEmpty ? candidates : content).min {
                ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX)
            }
            setFocus(start?.view)
            return
        }
        if let next = Self.nextView(from: current, origin: origin, direction: direction, in: scope, window: window, candidates: candidates) {
            setFocus(next)
            reveal(next)
        }
    }

    static func nextView(from current: UIView, origin: CGRect, direction: ControllerCursorDirection,
                         in scope: UIView, window: UIWindow, candidates: [Item]) -> UIView? {
        let scroll = scrollTarget(containing: current, direction: direction)
        let eligible = candidates.filter { item in
            item.view !== current && (scroll.map { item.view.isDescendant(of: $0.view) } ?? true)
        }
        if let next = nearest(to: origin, direction, among: eligible) { return next.view }
        guard let (container, target) = scroll else { return nil }

        // Scroll before leaving the container, then measure how far the content actually moved.
        let previous = container.contentOffset
        container.setContentOffset(target, animated: false)
        container.layoutIfNeeded()
        // The list may have recycled the original cell during layout.
        let moved = origin.offsetBy(dx: previous.x - container.contentOffset.x, dy: previous.y - container.contentOffset.y)
        let revealed = items(in: scope, window: window).filter { $0.view.isDescendant(of: container) }
        return nearest(to: moved, direction, among: revealed)?.view
    }

    private static func nearest(to origin: CGRect, _ direction: ControllerCursorDirection, among items: [Item]) -> Item? {
        var best: (item: Item, score: CGFloat)?
        for item in items {
            let dx = item.frame.midX - origin.midX
            let dy = item.frame.midY - origin.midY
            let along: CGFloat
            let across: CGFloat
            let overlaps: Bool
            switch direction {
            case .down: along = dy; across = abs(dx); overlaps = item.frame.maxX > origin.minX && item.frame.minX < origin.maxX
            case .up: along = -dy; across = abs(dx); overlaps = item.frame.maxX > origin.minX && item.frame.minX < origin.maxX
            case .right: along = dx; across = abs(dy); overlaps = item.frame.maxY > origin.minY && item.frame.minY < origin.maxY
            case .left: along = -dx; across = abs(dy); overlaps = item.frame.maxY > origin.minY && item.frame.minY < origin.maxY
            }
            guard along > 4 else { continue }
            // Items in line with the cursor win over nearer ones off to the side.
            let score = along + (overlaps ? 0 : across * 3)
            if score < best?.score ?? .greatestFiniteMagnitude { best = (item, score) }
        }
        return best?.item
    }

    /// Find the innermost scroll view with room to move along the requested axis.
    private static func scrollTarget(containing view: UIView, direction: ControllerCursorDirection) -> (view: UIScrollView, offset: CGPoint)? {
        let horizontal = direction == .left || direction == .right
        let forward = direction == .right || direction == .down
        var current = view.superview
        while let candidate = current {
            current = candidate.superview
            guard let scroll = candidate as? UIScrollView, scroll.isScrollEnabled else { continue }
            let insets = scroll.adjustedContentInset
            let viewport = horizontal ? scroll.bounds.width : scroll.bounds.height
            let content = horizontal ? scroll.contentSize.width : scroll.contentSize.height
            let start = -(horizontal ? insets.left : insets.top)
            let end = content - viewport + (horizontal ? insets.right : insets.bottom)
            guard viewport > 0, end > start + 1 else { continue }

            var target = scroll.contentOffset
            let position = horizontal ? target.x : target.y
            let remaining = forward ? end - position : position - start
            guard remaining > 1 else { continue }
            let distance = min(remaining, viewport * 0.5)
            let next = position + (forward ? distance : -distance)
            if horizontal { target.x = next } else { target.y = next }
            return (scroll, target)
        }
        return nil
    }

    private func reveal(_ view: UIView) {
        var current = view.superview
        while let candidate = current {
            if let scrollView = candidate as? UIScrollView, scrollView.isScrollEnabled {
                scrollView.scrollRectToVisible(view.convert(view.bounds, to: scrollView).insetBy(dx: 0, dy: -24), animated: false)
                return
            }
            current = candidate.superview
        }
    }

}

// MARK: - Acting

extension ControllerFocusEngine {

    /// Left and right change a slider, stepper or segmented control under the cursor.
    private func adjust(_ direction: ControllerCursorDirection) -> Bool {
        guard let focused, Self.rowPath(for: focused) == focusedRow, Self.canAct(on: focused, in: scope) else { return false }
        return Self.adjust(direction, on: focused)
    }

    static func adjust(_ direction: ControllerCursorDirection, on focused: UIView) -> Bool {
        guard direction == .left || direction == .right else { return false }
        let sign: Float = direction == .right ? 1 : -1
        if let anchor = focused as? ControllerFocusAnchorView, let adjust = anchor.adjust {
            adjust(direction == .right ? 1 : -1)
            return true
        }
        if let slider = Self.control(UISlider.self, in: focused) {
            let step = (slider.maximumValue - slider.minimumValue) / 20
            slider.setValue(slider.value + sign * step, animated: true)
            slider.sendActions(for: .valueChanged)
            return true
        }
        if let stepper = Self.control(UIStepper.self, in: focused) {
            stepper.value += Double(sign) * stepper.stepValue
            stepper.sendActions(for: .valueChanged)
            return true
        }
        if let segments = Self.control(UISegmentedControl.self, in: focused) {
            let next = segments.selectedSegmentIndex + Int(sign)
            guard (0..<segments.numberOfSegments).contains(next) else { return true }
            segments.selectedSegmentIndex = next
            segments.sendActions(for: .valueChanged)
            return true
        }
        return false
    }

    /// A control can be hidden, disabled or recycled between focus and the next press.
    static func canAct(on view: UIView, in scope: UIView?) -> Bool {
        guard let scope, view.isDescendant(of: scope) else { return false }
        if let window = view.window, visibleFrame(of: view, in: scope, window: window) == nil { return false }
        if let anchor = view as? ControllerFocusAnchorView, !anchor.isEnabled { return false }
        if let control = view as? UIControl, !control.isEnabled || !control.isUserInteractionEnabled { return false }
        var ancestor: UIView? = view
        while let candidate = ancestor {
            if candidate.isHidden || candidate.alpha <= 0.01 { return false }
            if candidate === scope { break }
            ancestor = candidate.superview
        }
        return true
    }

    private func activate(in scope: UIView, window: UIWindow) {
        guard let focused, focused.window != nil else {
            move(.down, in: scope, window: window)
            return
        }
        guard Self.rowPath(for: focused) == focusedRow, Self.canAct(on: focused, in: scope) else {
            clearFocus()
            return
        }
        if let anchor = focused as? ControllerFocusAnchorView
            ?? Self.firstDescendant(of: focused, where: { ($0 as? ControllerFocusAnchorView)?.isEnabled == true }) as? ControllerFocusAnchorView {
            guard Self.canAct(on: anchor, in: scope) else { return }
            anchor.action()
        } else if let toggle = Self.control(UISwitch.self, in: focused) {
            toggle.setOn(!toggle.isOn, animated: true)
            toggle.sendActions(for: .valueChanged)
        } else if let field = Self.control(UITextField.self, in: focused) {
            if let top = Self.topController(in: window) {
                keyboard = presentKeyboard(for: field, from: top)
            }
        } else if let cell = focused as? UICollectionViewCell, let list = Self.enclosing(UICollectionView.self, of: cell),
                  let indexPath = list.indexPath(for: cell) {
            if let button = Self.control(UIButton.self, in: cell), button.menu != nil {
                Self.press(button)
            } else if list.delegate?.collectionView?(list, shouldSelectItemAt: indexPath) ?? true {
                // A navigation link or a selectable row; the list's coordinator handles it.
                let primary = #selector(UICollectionViewDelegate.collectionView(_:performPrimaryActionForItemAt:))
                if list.delegate?.responds(to: primary) == true {
                    list.delegate?.collectionView?(list, performPrimaryActionForItemAt: indexPath)
                } else {
                    list.delegate?.collectionView?(list, didSelectItemAt: indexPath)
                }
            }
        } else if let cell = focused as? UITableViewCell, let table = Self.enclosing(UITableView.self, of: cell),
                  let indexPath = table.indexPath(for: cell) {
            Self.selectRow(at: indexPath, in: table)
        } else if let button = focused as? UIButton {
            Self.press(button)
        } else if let control = focused as? UIControl {
            control.sendActions(for: .primaryActionTriggered)
        }
    }

    private static func canSelectRow(at path: IndexPath, in table: UITableView) -> Bool {
        guard table.isEditing ? table.allowsSelectionDuringEditing : table.allowsSelection,
              table.isUserInteractionEnabled, path.section >= 0, path.section < table.numberOfSections,
              path.row >= 0, path.row < table.numberOfRows(inSection: path.section) else { return false }
        return table.delegate?.tableView?(table, shouldHighlightRowAt: path) ?? true
    }

    /// UIKit does not consult selection delegates for programmatic selections.
    static func selectRow(at path: IndexPath, in table: UITableView) {
        guard canSelectRow(at: path, in: table) else { return }
        var target = path
        if let delegate = table.delegate, delegate.responds(to: #selector(UITableViewDelegate.tableView(_:willSelectRowAt:))) {
            guard let selected = delegate.tableView?(table, willSelectRowAt: path),
                  selected == path || canSelectRow(at: selected, in: table) else { return }
            target = selected
        }
        table.selectRow(at: target, animated: false, scrollPosition: .none)
        table.delegate?.tableView?(table, didSelectRowAt: target)
    }

    private static func press(_ button: UIButton) {
        if #available(iOS 17.4, *) {
            button.performPrimaryAction()
        } else {
            button.sendActions(for: .primaryActionTriggered)
            button.sendActions(for: .touchUpInside)
        }
    }

    private static func enclosing<Container: UIView>(_ type: Container.Type, of view: UIView) -> Container? {
        var current = view.superview
        while let candidate = current {
            if let match = candidate as? Container { return match }
            current = candidate.superview
        }
        return nil
    }

    /// B: end text entry, close an open menu, go back a level, else close the sheet.
    private func goBack(window: UIWindow) {
        if let responder = window.firstResponderView, responder is UITextField || responder is UITextView {
            responder.resignFirstResponder()
            return
        }
        guard let top = Self.topController(in: window) else { return }
        clearFocus()
        if Self.openMenu(in: window) != nil {
            top.view.endEditing(true)
            Self.dismissMenus(in: top.view)
            return
        }
        guard top !== window.rootViewController else { return }
        if let navigation = Self.navigationController(in: top), navigation.viewControllers.count > 1 {
            navigation.popViewController(animated: true)
            return
        }
        guard !top.isModalInPresentation else { return }
        let presentation = top.presentationController
        top.dismiss(animated: true) {
            // SwiftUI clears a sheet's binding from this callback; a programmatic dismissal
            // does not send it, which would leave the sheet unable to open again.
            if let presentation {
                presentation.delegate?.presentationControllerDidDismiss?(presentation)
            }
        }
    }

    private static func dismissMenus(in view: UIView) {
        if let button = view as? UIButton { button.contextMenuInteraction?.dismissMenu() }
        for interaction in view.interactions {
            (interaction as? UIContextMenuInteraction)?.dismissMenu()
        }
        view.subviews.forEach(dismissMenus)
    }

    private static func navigationController(in controller: UIViewController) -> UINavigationController? {
        if let navigation = controller as? UINavigationController {
            if let visible = navigation.visibleViewController, let nested = navigationController(in: visible) { return nested }
            return navigation.viewControllers.count > 1 ? navigation : nil
        }
        for child in controller.children.reversed() where child.viewIfLoaded?.window != nil && child.viewIfLoaded?.isHidden == false {
            if let navigation = navigationController(in: child) { return navigation }
        }
        return nil
    }

}

// MARK: - Ring

extension ControllerFocusEngine {

    private func setFocus(_ view: UIView?) {
        // Leaving a text field puts the keyboard away.
        if let editing = focused, editing !== view, let field = Self.control(UITextField.self, in: editing), field.isFirstResponder {
            field.resignFirstResponder()
        }
        focused = view
        guard let view, let window = view.window else {
            clearFocus()
            return
        }
        focusedRow = Self.rowPath(for: view)
        if ring.superview !== window { window.addSubview(ring) }
        window.bringSubviewToFront(ring)
        ring.isHidden = false
        ring.frame = view.convert(view.bounds, to: window).insetBy(dx: -2, dy: -2)
        if displayLink == nil {
            let link = OwnedDisplayLink(owner: self) { [weak self] in
                MainActor.assumeIsolated { self?.trackFocus() }
            }
            link.start()
            displayLink = link
        }
    }

    /// Keeps the ring on its item while lists scroll and sheets animate, and drops it when
    /// the item goes away.
    private func trackFocus() {
        guard let focused, let window = focused.window, ring.superview === window,
              let scope, Self.rowPath(for: focused) == focusedRow, Self.canAct(on: focused, in: scope),
              (Self.openMenu(in: window) ?? Self.topController(in: window)?.viewIfLoaded) === scope else {
            clearFocus()
            return
        }
        let frame = focused.convert(focused.bounds, to: window).insetBy(dx: -2, dy: -2)
        if ring.frame != frame { ring.frame = frame }
    }

    private func clearFocus() {
        focused = nil
        focusedRow = nil
        ring.isHidden = true
        ring.removeFromSuperview()
        displayLink?.stop()
        displayLink = nil
    }
}

private final class ControllerFocusRingView: UIView {
    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.borderWidth = 3
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        layer.borderColor = tintColor.cgColor
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        layer.borderColor = tintColor.cgColor
    }
}

private extension UIView {
    var firstResponderView: UIView? {
        if isFirstResponder { return self }
        for subview in subviews {
            if let responder = subview.firstResponderView { return responder }
        }
        return nil
    }
}

// MARK: - SwiftUI

/// Marks where a SwiftUI control sits, so the engine can put the cursor on it.
final class ControllerFocusAnchorView: UIView {
    var action: () -> Void = {}
    /// Set for a control that left and right change, such as a drawn slider: -1 or 1.
    var adjust: ((Int) -> Void)?
    var isEnabled = true
}

private struct ControllerFocusAnchor: UIViewRepresentable {
    let action: () -> Void
    var adjust: ((Int) -> Void)?
    var isActive = true
    @Environment(\.isEnabled) private var isEnabled

    func makeUIView(context: Context) -> ControllerFocusAnchorView {
        let view = ControllerFocusAnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: ControllerFocusAnchorView, context: Context) {
        view.action = action
        view.adjust = adjust
        view.isEnabled = isEnabled && isActive
    }
}

/// A button style that also tells the controller cursor where the button is. Use through
/// `.controllerButtonStyle(_:)` wherever a button is given its own style.
public struct ControllerFocusableStyledButton<Base: PrimitiveButtonStyle>: PrimitiveButtonStyle {
    let base: Base

    public func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(base)
            .background(ControllerFocusAnchor(action: configuration.trigger))
    }
}

/// The same for a style that only draws the button (`ButtonStyle`).
public struct ControllerFocusableDrawnButton<Base: ButtonStyle>: PrimitiveButtonStyle {
    let base: Base

    public func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(base)
            .background(ControllerFocusAnchor(action: configuration.trigger))
    }
}

/// Wraps whatever button style is in effect and tells the cursor where the button is and
/// how to press it. A SwiftUI button has no view and takes its touches inside SwiftUI, so
/// nothing in UIKit can press it from outside.
public struct ControllerFocusableButtonStyle: PrimitiveButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .background(ControllerFocusAnchor(action: configuration.trigger))
    }
}

/// Sits in a screen that moves its own controller cursor.
final class ControllerFocusBespokeMarkerView: UIView {}

private struct BespokeControllerNavigationMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> ControllerFocusBespokeMarkerView {
        let view = ControllerFocusBespokeMarkerView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ControllerFocusBespokeMarkerView, context: Context) {}
}
#endif

public extension View {
    /// Lets a game controller reach a control that is not a list row: the cursor can rest on
    /// it and A runs `action`. Rows of a `List` or `Form`, toggles and bar buttons need nothing.
    /// Pass `isEnabled: false` while a press would do nothing, so the cursor skips it.
    @ViewBuilder
    func controllerFocusable(isEnabled: Bool = true, action: @escaping () -> Void) -> some View {
        #if os(iOS)
        background(ControllerFocusAnchor(action: action, isActive: isEnabled))
        #else
        self
        #endif
    }

    /// Lets a game controller change a control that is drawn by hand, such as a slider made of
    /// shapes and a drag gesture: the cursor can rest on it, left and right call `adjust` with
    /// -1 or 1, and A runs `action`. A system `Slider` or `Stepper` needs nothing.
    @ViewBuilder
    func controllerAdjustable(action: @escaping () -> Void = {}, adjust: @escaping (Int) -> Void) -> some View {
        #if os(iOS)
        background(ControllerFocusAnchor(action: action, adjust: adjust))
        #else
        self
        #endif
    }

    /// Makes every button below that keeps the style it inherits reachable by the controller
    /// cursor. A button given its own style needs `.controllerFocusable(action:)`.
    @ViewBuilder
    func controllerFocusableButtons() -> some View {
        #if os(iOS)
        buttonStyle(ControllerFocusableButtonStyle())
        #else
        self
        #endif
    }

    /// `buttonStyle(_:)` that keeps the buttons reachable by the controller cursor on iOS.
    @ViewBuilder
    func controllerButtonStyle<S: PrimitiveButtonStyle>(_ style: S) -> some View {
        #if os(iOS)
        buttonStyle(ControllerFocusableStyledButton(base: style))
        #else
        buttonStyle(style)
        #endif
    }

    /// `buttonStyle(_:)` that keeps the buttons reachable by the controller cursor on iOS.
    @ViewBuilder
    func controllerButtonStyle<S: ButtonStyle>(_ style: S) -> some View {
        #if os(iOS)
        buttonStyle(ControllerFocusableDrawnButton(base: style))
        #else
        buttonStyle(style)
        #endif
    }

    /// Marks a presented screen that moves its own controller cursor, so the app-wide one
    /// stands down while that screen is the topmost one.
    @ViewBuilder
    func bespokeControllerNavigation(enabled: Bool = true) -> some View {
        #if os(iOS)
        background {
            if enabled { BespokeControllerNavigationMarker() }
        }
        #else
        self
        #endif
    }
}

/// A `DisclosureGroup` the controller cursor can open and close. A disclosure group takes its
/// touches inside SwiftUI, so nothing outside it can press its arrow; this one keeps its own
/// state and gives the cursor a stop beside the arrow, which leaves the label free to be a
/// link of its own.
public struct ControllerDisclosureGroup<Label: View, Content: View>: View {
    private let label: Label
    private let content: Content
    @State private var isExpanded = false

    /// Width and height of the cursor's stop beside the arrow.
    private static var toggleStopSize: CGFloat { 28 }

    /// Creates a disclosure row with `label` beside the arrow and `content` shown when expanded.
    /// On tvOS the content is always visible below the label.
    public init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.content = content()
        self.label = label()
    }

    /// Shows a controller stop beside the disclosure arrow on iOS and the label above always-visible content on tvOS.
    public var body: some View {
        #if os(tvOS)
        // tvOS has no disclosure group; its screens lay these out themselves.
        VStack(alignment: .leading) {
            label
            content
        }
        #else
        DisclosureGroup(isExpanded: $isExpanded) {
            content
        } label: {
            HStack(spacing: 0) {
                label
                Spacer(minLength: 0)
                Color.clear
                    .frame(width: Self.toggleStopSize, height: Self.toggleStopSize)
                    .controllerFocusable { withAnimation { isExpanded.toggle() } }
                    .accessibilityHidden(true)
            }
        }
        #endif
    }
}

/// A `NavigationLink` the controller cursor can open. A link takes its touches inside
/// SwiftUI and ignores button styles, so nothing outside it can press it; this one can also
/// be opened through its binding.
public struct ControllerNavigationLink<Destination: View, Label: View>: View {
    private let destination: Destination
    private let label: Label
    @State private var isActive = false

    public init(destination: Destination, @ViewBuilder label: () -> Label) {
        self.destination = destination
        self.label = label()
    }

    public init(@ViewBuilder destination: () -> Destination, @ViewBuilder label: () -> Label) {
        self.destination = destination()
        self.label = label()
    }

    public var body: some View {
        #if os(iOS)
        // The binding form is deprecated in favour of value links, which would mean a route
        // type per screen; it is the only form one view can drive for both touch and pad.
        NavigationLink(destination: destination, isActive: $isActive) { label }
            .controllerFocusable { isActive = true }
        #else
        NavigationLink(destination: destination) { label }
        #endif
    }
}
