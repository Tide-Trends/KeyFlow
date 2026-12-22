import UIKit

/// Swipe-typing trail: full strength near the finger, then tapering in width and fading out from the
/// middle of the trail back to its tail.
final class SwipeTrailView: UIView {

    var color: UIColor = .systemBlue
    private var points: [CGPoint] = []
    private static let maxPoints = 44

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func begin(with initial: [CGPoint]) {
        layer.removeAllAnimations()
        alpha = 1
        points = Array(initial.suffix(Self.maxPoints))
        setNeedsDisplay()
    }

    func add(_ point: CGPoint) {
        if let last = points.last, hypot(last.x - point.x, last.y - point.y) < 2 { return }
        points.append(point)
        if points.count > Self.maxPoints { points.removeFirst(points.count - Self.maxPoints) }
        setNeedsDisplay()
    }

    func fadeOut() {
        guard !points.isEmpty else { return }
        UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = 0
        } completion: { _ in
            self.clear()
        }
    }

    func clear() {
        points.removeAll()
        alpha = 1
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard points.count >= 2, let ctx = UIGraphicsGetCurrentContext() else { return }
        // Round off corners, then draw the trail as one filled ribbon (no joints, so no dots).
        var pts = points
        if pts.count >= 3 {
            var smooth = [pts[0]]
            for i in 0..<(pts.count - 1) {
                let a = pts[i], b = pts[i + 1]
                smooth.append(CGPoint(x: a.x * 0.75 + b.x * 0.25, y: a.y * 0.75 + b.y * 0.25))
                smooth.append(CGPoint(x: a.x * 0.25 + b.x * 0.75, y: a.y * 0.25 + b.y * 0.75))
            }
            smooth.append(pts[pts.count - 1])
            pts = smooth
        }
        let n = pts.count
        let maxHalf: CGFloat = 7.5
        var left: [CGPoint] = [], right: [CGPoint] = []
        for i in 0..<n {
            let p = pts[i], next = pts[min(n - 1, i + 1)], prev = pts[max(0, i - 1)]
            var dx = next.x - prev.x, dy = next.y - prev.y
            let len = max(0.001, hypot(dx, dy))
            dx /= len; dy /= len
            let t = CGFloat(i) / CGFloat(n - 1)          // 0 = tail, 1 = finger
            let half = maxHalf * t * t * (3 - 2 * t)
            left.append(CGPoint(x: p.x - dy * half, y: p.y + dx * half))
            right.append(CGPoint(x: p.x + dy * half, y: p.y - dx * half))
        }
        let path = UIBezierPath()
        path.move(to: left[0])
        for p in left.dropFirst() { path.addLine(to: p) }
        for p in right.reversed() { path.addLine(to: p) }
        path.close()
        let head = pts[n - 1]
        ctx.setShadow(offset: .zero, blur: 12, color: color.withAlphaComponent(0.55).cgColor)
        ctx.setAlpha(0.42)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        color.setFill()
        path.fill()
        UIBezierPath(ovalIn: CGRect(x: head.x - maxHalf, y: head.y - maxHalf, width: maxHalf * 2, height: maxHalf * 2)).fill()
        ctx.endTransparencyLayer()
    }
}
