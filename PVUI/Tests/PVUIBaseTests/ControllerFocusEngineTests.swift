#if os(iOS)
import Testing
import UIKit
@testable import PVUIBase

@MainActor
struct ControllerFocusEngineTests {
    @MainActor private final class Rows: NSObject, UITableViewDataSource, UITableViewDelegate {
        var highlight = true
        var target: IndexPath?
        var selections: [IndexPath] = []

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 2 }
        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell { UITableViewCell() }
        func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool { highlight }
        func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? { target }
        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) { selections.append(indexPath) }
    }

    @Test func tableSelectionHonorsVetoAndRedirection() {
        let rows = Rows()
        let table = UITableView()
        table.dataSource = rows
        table.delegate = rows
        table.reloadData()
        let first = IndexPath(row: 0, section: 0)
        let second = IndexPath(row: 1, section: 0)
        rows.target = first
        table.allowsSelection = false
        ControllerFocusEngine.selectRow(at: first, in: table)
        table.allowsSelection = true
        rows.highlight = false
        ControllerFocusEngine.selectRow(at: first, in: table)
        rows.highlight = true
        rows.target = nil
        ControllerFocusEngine.selectRow(at: first, in: table)
        #expect(rows.selections.isEmpty)
        #expect(table.indexPathForSelectedRow == nil)
        rows.target = second
        ControllerFocusEngine.selectRow(at: first, in: table)
        #expect(rows.selections == [second])
        #expect(table.indexPathForSelectedRow == second)
    }

    @Test func horizontalPressAdjustsWithoutActivating() {
        let anchor = ControllerFocusAnchorView()
        var directions: [Int] = []
        anchor.adjust = { directions.append($0) }
        anchor.action = { Issue.record("Adjustment activated the row") }
        #expect(ControllerFocusEngine.adjust(.right, on: anchor))
        #expect(ControllerFocusEngine.adjust(.left, on: anchor))
        #expect(!ControllerFocusEngine.adjust(.up, on: anchor))
        #expect(directions == [1, -1])
    }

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

    @Test func keyboardCoversURLsAndCaseSensitiveCredentials() {
        let lower = ControllerKeyboardView.rows(uppercase: false, symbols: false)
        let upper = ControllerKeyboardView.rows(uppercase: true, symbols: false)
        let symbols = ControllerKeyboardView.rows(uppercase: false, symbols: true)
        let characters = Set((lower + upper + symbols).joined() + " ")
        let printable = Set((32...126).compactMap { UnicodeScalar($0).map(Character.init) })
        #expect(characters == printable)
    }

    @Test func scrollingByTouchInvalidatesClippedAction() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        // canAct also checks the scope itself, so the window must be visible before scrolling.
        window.isHidden = false
        defer { window.isHidden = true }
        let list = UIScrollView(frame: CGRect(x: 0, y: 100, width: 320, height: 180))
        list.contentSize = CGSize(width: 320, height: 400)
        window.addSubview(list)
        let button = UIButton(frame: CGRect(x: 20, y: 10, width: 100, height: 40))
        list.addSubview(button)
        #expect(ControllerFocusEngine.canAct(on: button, in: window))
        list.contentOffset.y = 60
        #expect(!ControllerFocusEngine.canAct(on: button, in: window))
        list.contentOffset.y = 0
        #expect(ControllerFocusEngine.canAct(on: button, in: window))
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

    @Test func narrowDeleteButtonIsReachableFromLoad() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let cell = UICollectionViewCell(frame: CGRect(x: 0, y: 40, width: 320, height: 48))
        window.addSubview(cell)
        let load = ControllerFocusAnchorView(frame: CGRect(x: 180, y: 8, width: 60, height: 32))
        let delete = ControllerFocusAnchorView(frame: CGRect(x: 260, y: 14, width: 14, height: 20))
        cell.contentView.addSubview(load)
        cell.contentView.addSubview(delete)
        let candidates = ControllerFocusEngine.items(in: window, window: window)
        let next = ControllerFocusEngine.nextView(from: load, origin: load.convert(load.bounds, to: nil),
                                                  direction: .right, in: window, window: window, candidates: candidates)
        #expect(next === delete)
        delete.isEnabled = false
        let remaining = ControllerFocusEngine.items(in: window, window: window)
        #expect(remaining.map { $0.view } == [load])
    }

    @Test("A horizontal chip strip scrolls before focus leaves it", arguments: [0, 12])
    func scrollToClippedChips(visibleWidth: Int) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 480))
        let strip = UIScrollView(frame: CGRect(x: 80, y: 60, width: 240, height: 60))
        strip.contentInsetAdjustmentBehavior = .never
        strip.contentInset = UIEdgeInsets(top: 4, left: 8, bottom: 0, right: 12)
        strip.contentSize = CGSize(width: 420, height: 56)
        window.addSubview(strip)
        let outside = UIButton(frame: CGRect(x: 330, y: 70, width: 60, height: 40))
        window.addSubview(outside)
        let first = UIButton(frame: CGRect(x: 10, y: 6, width: 60, height: 40))
        let middle = UIButton(frame: CGRect(x: 136, y: 6, width: 60, height: 40))
        let last = UIButton(frame: CGRect(x: 232 - CGFloat(visibleWidth), y: 6, width: 80, height: 40))
        for chip in [first, middle, last] { strip.addSubview(chip) }
        strip.contentOffset = CGPoint(x: -8, y: -4)

        func move(_ direction: ControllerCursorDirection, from view: UIView) -> UIView? {
            ControllerFocusEngine.nextView(from: view, origin: view.convert(view.bounds, to: nil), direction: direction,
                                           in: window, window: window, candidates: ControllerFocusEngine.items(in: window, window: window))
        }

        let right = move(.right, from: middle)
        #expect(right === last)
        #expect(strip.contentOffset == CGPoint(x: 112, y: -4))
        let left = move(.left, from: middle)
        #expect(left === first)
        #expect(strip.contentOffset == CGPoint(x: -8, y: -4))
        strip.contentOffset.x = 192
        let beyond = move(.right, from: last)
        #expect(beyond === outside)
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
