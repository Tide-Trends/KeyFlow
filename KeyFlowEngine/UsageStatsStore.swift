import Foundation

/// Per-day typing counts (numbers only, never text) for the weekly summary in the app.
public final class UsageStatsStore {

    public static let shared = UsageStatsStore()

    public struct Day: Codable, Equatable {
        public var words = 0
        public var corrected = 0
        public var undone = 0
        public var swiped = 0
        /// Words typed in a run, and how long those runs took: only for the speed shown in the app.
        public var timedWords = 0
        public var typingSeconds = 0.0
        public init() {}

        /// Days saved before a counter existed count it as zero.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            words = try c.decodeIfPresent(Int.self, forKey: .words) ?? 0
            corrected = try c.decodeIfPresent(Int.self, forKey: .corrected) ?? 0
            undone = try c.decodeIfPresent(Int.self, forKey: .undone) ?? 0
            swiped = try c.decodeIfPresent(Int.self, forKey: .swiped) ?? 0
            timedWords = try c.decodeIfPresent(Int.self, forKey: .timedWords) ?? 0
            typingSeconds = try c.decodeIfPresent(Double.self, forKey: .typingSeconds) ?? 0
        }

        /// Words per minute while typing without long pauses; nil until there is enough to go by.
        public var wordsPerMinute: Int? {
            guard timedWords >= 20, typingSeconds > 0 else { return nil }
            return Int((Double(timedWords) / typingSeconds * 60).rounded())
        }
    }

    public enum Event { case word, corrected, undone, swiped }

    private let defaults: UserDefaults
    private var days: [String: Day] = [:]
    private var pending = 0
    private var lastWordAt: Date?
    private static let key = "keyflow.usagestats.v1"

    public init(defaults: UserDefaults = KeyFlowConstants.sharedDefaults) {
        self.defaults = defaults
        reload()
    }

    public func reload() {
        if let data = defaults.data(forKey: Self.key), let d = try? JSONDecoder().decode([String: Day].self, from: data) { days = d }
    }

    public func record(_ event: Event, on date: Date = Date()) {
        let k = Self.dayKey(date)
        var d = days[k] ?? Day()
        switch event {
        case .word:
            d.words += 1
            // A pause of 5 seconds or more is thinking, not typing.
            if let last = lastWordAt, case let gap = date.timeIntervalSince(last), gap > 0, gap < 5 {
                d.timedWords += 1
                d.typingSeconds += gap
            }
            lastWordAt = date
        case .corrected: d.corrected += 1
        case .undone: d.undone += 1
        case .swiped: d.swiped += 1
        }
        days[k] = d
        pending += 1
        if pending >= 15 { flush() }
    }

    public func flush() {
        pending = 0
        if days.count > 130 {
            let keep = Set(days.keys.sorted().suffix(120))
            days = days.filter { keep.contains($0.key) }
        }
        if let data = try? JSONEncoder().encode(days) { defaults.set(data, forKey: Self.key) }
    }

    public func reset() {
        days.removeAll()
        pending = 0
        defaults.removeObject(forKey: Self.key)
    }

    /// Totals for the 7 days ending on `date`.
    public func lastWeek(endingOn date: Date = Date()) -> Day {
        var total = Day()
        for i in 0..<7 {
            guard let day = Calendar.current.date(byAdding: .day, value: -i, to: date), let d = days[Self.dayKey(day)] else { continue }
            total.words += d.words; total.corrected += d.corrected; total.undone += d.undone; total.swiped += d.swiped
            total.timedWords += d.timedWords; total.typingSeconds += d.typingSeconds
        }
        return total
    }

    /// Words per day for the last `count` days, oldest first; days without typing are zero.
    public func recentDays(_ count: Int, endingOn date: Date = Date()) -> [(date: Date, day: Day)] {
        (0..<count).reversed().compactMap { back in
            Calendar.current.date(byAdding: .day, value: -back, to: date).map { ($0, days[Self.dayKey($0)] ?? Day()) }
        }
    }

    /// Days in a row with typing. Today not having any yet doesn't end the streak.
    public func streak(endingOn date: Date = Date()) -> Int {
        var n = 0, back = 0
        if (days[Self.dayKey(date)]?.words ?? 0) == 0 { back = 1 }
        while let day = Calendar.current.date(byAdding: .day, value: -back, to: date), (days[Self.dayKey(day)]?.words ?? 0) > 0 {
            n += 1; back += 1
        }
        return n
    }

    /// The most words typed in one day, of the days kept.
    public var bestDay: Int { days.values.map(\.words).max() ?? 0 }

    private static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
