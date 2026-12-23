#if os(iOS)
import Testing
import UIKit
@testable import PVUIBase

@MainActor
struct ControllerFocusEngineTests {
    @Test func activationRechecksFocusEligibility() {
        let scope = UIView()
        let anchor = ControllerFocusAnchorView()
        anchor.isUserInteractionEnabled = false
        scope.addSubview(anchor)
        #expect(ControllerFocusEngine.canAct(on: anchor, in: scope))
        anchor.isEnabled = false
        #expect(!ControllerFocusEngine.canAct(on: anchor, in: scope))
        anchor.isEnabled = true
        anchor.removeFromSuperview()
        #expect(!ControllerFocusEngine.canAct(on: anchor, in: scope))
    }

    @Test func keyboardMasksSecureInput() {
        let field = UITextField()
        field.placeholder = "Password"
        field.isSecureTextEntry = true
        let model = ControllerKeyboardModel(field: field)
        #expect(model.displayText == "Password")
        model.insert("A9!")
        #expect(model.displayText == "•••")
        model.deleteBackward()
        #expect(model.displayText == "••")
        #expect(field.text == "A9")
        field.isSecureTextEntry = false
        #expect(model.displayText == "A9")
    }

    @Test func compositeRowHasIndependentActions() {
        let cell = UITableViewCell()
        let load = ControllerFocusAnchorView()
        let delete = ControllerFocusAnchorView()
        let toggle = UISwitch()
        let disabled = UIButton()
        disabled.isEnabled = false
        let hidden = UIButton()
        hidden.isHidden = true
        let root = UIView()
        root.addSubview(cell)
        for view in [load, delete, toggle, disabled, hidden] as [UIView] {
            cell.contentView.addSubview(view)
        }

        var targets: [UIView] = []
        ControllerFocusEngine.collect(from: root, into: &targets)
        #expect(targets == [load, delete, toggle])
    }

    @Test func scrollBeforeMovingToHeader() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let list = UIScrollView(frame: CGRect(x: 0, y: 80, width: 320, height: 300))
        list.contentInsetAdjustmentBehavior = .never
        list.contentSize = CGSize(width: 320, height: 600)
        window.addSubview(list)
        let header = UIButton(frame: CGRect(x: 0, y: 0, width: 200, height: 44))
        window.addSubview(header)
        let first = UIButton(frame: CGRect(x: 0, y: 0, width: 200, height: 44))
        let second = UIButton(frame: CGRect(x: 0, y: 100, width: 200, height: 44))
        list.addSubview(first)
        list.addSubview(second)
        list.contentOffset.y = 100

        func up(from view: UIView) -> UIView? {
            ControllerFocusEngine.nextView(from: view, origin: view.convert(view.bounds, to: nil), direction: .up,
                                           in: window, window: window, candidates: [.init(view: header, frame: header.frame)])
        }

        let previous = up(from: second)
        #expect(previous === first)
        #expect(list.contentOffset.y == 0)
        let outside = up(from: first)
        #expect(outside === header)
    }
}
#endif
