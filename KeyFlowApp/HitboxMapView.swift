import SwiftUI
import KeyFlowEngine

/// Visualizes the touch model: each key's real outline, where you actually tap it (dots),
/// the learned center (filled marker) and the learned spread (ellipse ≈ the adaptive hitbox).
struct HitboxMapView: View {
    @State private var stats: [Character: KeyTouchStats] = [:]
    @State private var showDots = true
    @State private var habits: [(pair: String, count: Int)] = []
    @State private var showConfirmReset = false
    @State private var decision = CorrectionDecisionModel()

    var body: some View {
        List {
            Section {
                keyboardMap
                    .frame(height: 210)
                    .listRowInsets(EdgeInsets(top: 12, leading: 8, bottom: 12, trailing: 8))
                Toggle("Show Individual Touches", isOn: $showDots)
            } footer: {
                Text("Red shading is the error heatmap: the redder a key, the more often a tap meant for it registered as a neighbouring key. Gray outlines are the visible keys. Dots are your recent taps, the blue marker is where KeyFlow now expects you to hit each key, and the ellipse is how much room it gives you. While typing, keys that are likely to come next get extra room on top of this.")
            }

            Section("Adjustments KeyFlow Is Making") {
                let rows = offsetRows
                if rows.isEmpty {
                    Text("Type a few sentences with KeyFlow to build your map.").foregroundStyle(.secondary)
                }
                ForEach(rows, id: \.key) { row in
                    LabeledContent {
                        Text(row.description).foregroundStyle(.secondary)
                    } label: {
                        Text(String(row.key).uppercased()).font(.body.monospaced().weight(.semibold))
                    }
                }
            }

            Section {
                if habits.isEmpty {
                    Text("Nothing yet. When you delete a letter and type a different one, it shows up here.").foregroundStyle(.secondary)
                }
                ForEach(habits, id: \.pair) { habit in
                    LabeledContent {
                        Text(habit.count == 1 ? "fixed once" : "fixed \(habit.count) times").foregroundStyle(.secondary)
                    } label: {
                        Text(habit.pair.replacingOccurrences(of: "->", with: " → ").uppercased()).font(.body.monospaced().weight(.semibold))
                    }
                }
            } header: {
                Text("Letters You Mix Up")
            } footer: {
                Text("Typed letter → letter you meant. Autocorrect now treats each of these swaps as more likely.")
            }

            Section {
                LabeledContent("Corrections kept", value: "\(decision.kept)")
                LabeledContent("Corrections undone", value: "\(decision.undone)")
                ForEach(Array(CorrectionDecisionModel.featureNames.enumerated()), id: \.offset) { i, name in
                    let w = decision.weights[i]
                    if abs(w) >= 0.05 {
                        LabeledContent(name, value: w > 0 ? String(format: "more eager (+%.2f)", w) : String(format: "more careful (%.2f)", w))
                    }
                }
            } header: {
                Text("How Autocorrect Decides")
            } footer: {
                Text("A small model decides whether to fix a word on its own. It starts from KeyFlow's defaults and adjusts from what you do: corrections you keep, ones you undo, and fixes you pick from the bar. Lines appear here once it has shifted away from the defaults.")
            }

            Section {
                Button("Reset Hitbox Learning", role: .destructive) { showConfirmReset = true }
                Button("Reset Correction Model", role: .destructive) {
                    decision.reset()
                    decision = CorrectionDecisionModel()
                }
            }
        }
        .navigationTitle("Error Heatmap")
        .onAppear(perform: reload)
        .refreshable { reload() }
        .confirmationDialog("Reset everything KeyFlow learned about your touch positions?", isPresented: $showConfirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) {
                TouchModel.shared.reset()
                reload()
            }
        }
    }

    private func reload() {
        TouchModel.shared.reload()
        stats = TouchModel.shared.learnedStats()
        if let data = KeyFlowConstants.sharedDefaults.data(forKey: KeyFlowConstants.charConfusionStorageKey),
           let counts = try? JSONDecoder().decode([String: Int].self, from: data) {
            habits = Array(counts.sorted { $0.value > $1.value }.prefix(10).map { ($0.key, $0.value) })
        } else {
            habits = []
        }
        decision = CorrectionDecisionModel()
    }

    private var offsetRows: [(key: Character, description: String)] {
        stats.compactMap { key, s -> (Character, Double, String)? in
            guard s.count >= 5 else { return nil }
            let dx = s.sumDX / Double(s.count) * 10   // in key widths
            let dy = s.sumDY / Double(s.count) / 0.34  // in key heights
            let mag = hypot(dx, dy)
            let horiz = abs(dx) < 0.05 ? "" : String(format: "%.0f%% %@", abs(dx) * 100, dx < 0 ? "left" : "right")
            let vert = abs(dy) < 0.05 ? "" : String(format: "%.0f%% %@", abs(dy) * 100, dy < 0 ? "high" : "low")
            let text = [horiz, vert].filter { !$0.isEmpty }.joined(separator: ", ")
            let tilt = TouchModel.shared.tiltDegrees(for: key)
            let tiltText = abs(tilt) >= 8 ? String(format: " · tilted %.0f°", tilt) : ""
            return (key, mag, (text.isEmpty ? "no change needed" : "target moved " + text) + tiltText + " · missed \(s.misses ?? 0) of \(s.count)")
        }
        .sorted { $0.1 > $1.1 }
        .prefix(8)
        .map { ($0.0, $0.2) }
    }

    private var keyboardMap: some View {
        Canvas { ctx, size in
            let rowH = size.height / 3
            let keyW = size.width / 10
            func toView(_ p: CGPoint) -> CGPoint {
                // Normalized row centers 0.16 / 0.5 / 0.84 map to the three drawn rows.
                let row = (p.y - 0.16) / 0.34
                return CGPoint(x: p.x * size.width, y: rowH * (0.5 + row))
            }
            for (ch, center) in AppleKeyboardLayout.normalizedQWERTYCenters {
                let c = toView(center)
                let rect = CGRect(x: c.x - keyW / 2 + 2, y: c.y - rowH / 2 + 4, width: keyW - 4, height: rowH - 8)
                if let s = stats[ch], s.count >= 5, let misses = s.misses, misses > 0 {
                    // Heat: share of taps meant for this key that landed on a neighbour.
                    let rate = min(1, Double(misses) / Double(s.count) * 4)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 6), with: .color(.red.opacity(0.12 + 0.55 * rate)))
                }
                ctx.stroke(Path(roundedRect: rect, cornerRadius: 6), with: .color(.gray.opacity(0.45)), lineWidth: 1)
                ctx.draw(Text(String(ch).uppercased()).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: rect.minX + 7, y: rect.minY + 8))

                guard let s = stats[ch] else { continue }
                if showDots {
                    for (x, y) in zip(s.recentX, s.recentY) {
                        let p = toView(CGPoint(x: CGFloat(x), y: CGFloat(y)))
                        ctx.fill(Path(ellipseIn: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)), with: .color(.orange.opacity(0.55)))
                    }
                }
                if let learned = TouchModel.shared.expectedCenter(for: ch), s.count > 0 {
                    let sigma = TouchModel.shared.sigma(for: ch)
                    let lc = toView(learned)
                    let rx = CGFloat(sigma.x) * size.width * 1.2
                    let ry = CGFloat(sigma.y) / 0.34 * rowH * 1.2
                    let tilt = CGFloat(TouchModel.shared.tiltDegrees(for: ch)) * .pi / 180
                    let ellipse = Path(ellipseIn: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2))
                        .applying(CGAffineTransform(rotationAngle: tilt).concatenating(CGAffineTransform(translationX: lc.x, y: lc.y)))
                    ctx.stroke(ellipse, with: .color(.blue.opacity(0.5)), lineWidth: 1)
                    ctx.fill(Path(ellipseIn: CGRect(x: lc.x - 3.5, y: lc.y - 3.5, width: 7, height: 7)), with: .color(.blue))
                }
            }
        }
    }
}
