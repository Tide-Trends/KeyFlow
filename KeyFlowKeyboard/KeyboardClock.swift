import QuartzCore
import Foundation

/// The keyboard's time source and main-queue scheduler. Production uses the real clock and
/// `DispatchQueue.main`; the fast-typing tests swap in a virtual clock so timing-dependent
/// logic (typing bursts, delayed re-checks, suggestion refreshes) runs deterministically.
enum KeyboardClock {
    static var now: () -> CFTimeInterval = { CACurrentMediaTime() }
    static var scheduler: (TimeInterval, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Runs `block` on the main queue after `delay` seconds. Cancel the returned item to drop it.
    @discardableResult
    static func after(_ delay: TimeInterval, _ block: @escaping () -> Void) -> DispatchWorkItem {
        let work = DispatchWorkItem(block: block)
        scheduler(delay, work)
        return work
    }

    static func after(_ delay: TimeInterval, execute work: DispatchWorkItem) {
        scheduler(delay, work)
    }
}
