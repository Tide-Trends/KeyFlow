import SwiftUI
import Charts
import KeyFlowEngine

/// Typing speed, streak and words per day. Only counts are ever stored.
struct StatsView: View {
    private struct Bar: Identifiable {
        let date: Date
        let day: UsageStatsStore.Day
        var id: Date { date }
    }

    @State private var range = 14
    @State private var bars: [Bar] = []
    @State private var streak = 0
    @State private var best = 0
    @State private var week = UsageStatsStore.Day()
    @State private var selected: Date?

    private var picked: Bar? {
        guard let selected else { return nil }
        return bars.first { Calendar.current.isDate($0.date, inSameDayAs: selected) }
    }

    private var average: Int {
        let active = bars.filter { $0.day.words > 0 }
        return active.isEmpty ? 0 : active.reduce(0) { $0 + $1.day.words } / active.count
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Typing Speed", value: week.wordsPerMinute.map { "\($0) WPM" } ?? "Not enough yet")
                LabeledContent("Streak", value: streak == 1 ? "1 day" : "\(streak) days")
                LabeledContent("Best Day", value: "\(best.formatted()) words")
            } footer: {
                Text("Speed is measured over the last 7 days while you're typing; pauses of 5 seconds or more don't count.")
            }

            Section {
                Picker("Range", selection: $range) {
                    Text("2 Weeks").tag(14)
                    Text("30 Days").tag(30)
                    Text("90 Days").tag(90)
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)

                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text((picked?.day.words ?? average).formatted())
                            .font(.title2.weight(.bold).monospacedDigit())
                        Text(picked.map { $0.date.formatted(.dateTime.weekday().month().day()) } ?? "Average words on days you typed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Chart(bars) { bar in
                        BarMark(x: .value("Day", bar.date, unit: .day), y: .value("Words", bar.day.words), width: .ratio(0.7))
                            .foregroundStyle(Color.blue.opacity(picked == nil || picked?.id == bar.id ? 1 : 0.35))
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3))
                    }
                    .chartXSelection(value: $selected)
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                            AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                        }
                    }
                    .chartYAxis {
                        AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                            AxisGridLine().foregroundStyle(Color(.separator))
                            AxisValueLabel()
                        }
                    }
                    .frame(height: 180)
                }
                .padding(.vertical, 6)
            } header: {
                Text("Words Per Day")
            }
        }
        .navigationTitle("Typing Stats")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .onChange(of: range) { _, _ in load() }
    }

    private func load() {
        let store = UsageStatsStore.shared
        store.reload()
        bars = store.recentDays(range).map { Bar(date: Calendar.current.startOfDay(for: $0.date), day: $0.day) }
        streak = store.streak()
        best = store.bestDay
        week = store.lastWeek()
        selected = nil
    }
}
