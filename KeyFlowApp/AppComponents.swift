import SwiftUI
import KeyFlowEngine

/// iOS Settings-style row label: a white SF Symbol in a rounded colored tile.
struct SettingLabel: View {
    let title: String
    let systemImage: String
    var color: Color = .blue

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }
}

struct SettingToggle: View {
    let title: String
    let systemImage: String
    var color: Color = .blue
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) { SettingLabel(title: title, systemImage: systemImage, color: color) }
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var format: (Double) -> String = { String(Int($0)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value)).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: $value, in: range, step: step)
        }
    }
}

enum SharedStorage {
    static var isConnected: Bool { KeyFlowConstants.hasAppGroupAccess }
}
