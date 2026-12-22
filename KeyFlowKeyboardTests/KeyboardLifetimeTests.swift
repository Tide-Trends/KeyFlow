import XCTest
import UIKit
import KeyFlowEngine

/// iOS keeps one keyboard process alive for hours and makes a new controller in it every time the keyboard
/// opens. Anything a closed keyboard leaves behind adds up until iOS kills the process at its memory limit
/// and shows Apple's keyboard instead.
final class KeyboardLifetimeTests: XCTestCase {
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private func openAndClose(visit: (KeyboardViewController) -> Void = { _ in }) {
        autoreleasepool {
            let c = KeyboardViewController()
            c.loadViewIfNeeded()
            c.view.frame = CGRect(x: 0, y: 0, width: 402, height: 275)
            c.beginAppearanceTransition(true, animated: false); c.endAppearanceTransition()
            c.view.layoutIfNeeded()
            _ = UIGraphicsImageRenderer(size: c.view.bounds.size).image { c.view.layer.render(in: $0.cgContext) }
            visit(c)
            c.beginAppearanceTransition(false, animated: false); c.endAppearanceTransition()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    func testAClosedKeyboardIsFreed() {
        weak var controller: KeyboardViewController?
        var views: [() -> UIView?] = []
        openAndClose { c in
            controller = c
            func walk(_ v: UIView) { for s in v.subviews where !String(describing: type(of: s)).hasPrefix("_UI") { views.append({ [weak s] in s }); walk(s) } }
            walk(c.view)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertNil(controller)
        XCTAssertGreaterThan(views.count, 100)
        let left = views.compactMap { $0() }.map { String(describing: type(of: $0)) }
        XCTAssertTrue(left.isEmpty, "still in memory: \(Set(left))")
    }

    func testOpeningTheKeyboardManyTimesDoesNotGrowMemory() {
        LexiconStore.shared.ensureLoaded()
        BigramStore.shared.ensureLoaded()
        for _ in 0..<5 { openAndClose() }
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let before = Self.footprintMB()
        for _ in 0..<40 { openAndClose() }
        let growth = Self.footprintMB() - before
        print("MEM growth over 40 openings: \(growth) MB")
        XCTAssertLessThan(growth, 12, "It grew 86 MB before closed keyboards let go of their views")
    }

    func testLateWorkNeverTouchesTheFieldOfAClosedKeyboard() {
        let h = TypingSession(lag: .none)
        h.proxy.insertText("Hello wrold")
        h.vc.textDidChange(nil)
        h.vc.viewWillDisappear(false)
        h.vc.viewDidDisappear(false)
        let accesses = h.vc.fieldAccesses
        h.vc.textDidChange(nil)
        h.vc.selectionDidChange(nil)
        h.vc.refreshTopBarNow()
        h.vc.viewDidLayoutSubviews()
        h.clock.advance(by: 12)
        XCTAssertEqual(h.vc.fieldAccesses, accesses)
        XCTAssertEqual(h.proxy.document, "Hello wrold")

        // Opening it again picks the field back up.
        h.vc.viewWillAppear(false)
        XCTAssertGreaterThan(h.vc.fieldAccesses, accesses)
        XCTAssertEqual(h.vc.textDocumentProxy.documentContextBeforeInput, "Hello wrold")
    }
}
