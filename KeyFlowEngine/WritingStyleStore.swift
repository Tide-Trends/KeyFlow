import Foundation

/// Learns how you write from sentences you finish with KeyFlow (kept only on this iPhone), so
/// the "My Voice" rewrite can match your habits instead of a generic tone.
public final class WritingStyleStore {

    public static let shared = WritingStyleStore()

    private struct Profile: Codable {
        var samples: [String] = []
        var sentences = 0
        var lowercaseStarts = 0
        var noEndPunctuation = 0
        var withEmoji = 0
        var exclamations = 0
        var words = 0
    }

    private let defaults: UserDefaults
    private var profile = Profile()
    private static let key = "keyflow.writingstyle.v1"

    public init(defaults: UserDefaults = KeyFlowConstants.sharedDefaults) {
        self.defaults = defaults
        reload()
    }

    public func reload() {
        if let data = defaults.data(forKey: Self.key), let p = try? JSONDecoder().decode(Profile.self, from: data) {
            profile = p
        }
    }

    public var sentenceCount: Int { profile.sentences }
    public var samples: [String] { profile.samples }

    public func record(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let wordCount = s.split(separator: " ").count
        guard wordCount >= 3, s.count <= 200, s != profile.samples.last else { return }
        // Skip anything that looks like an address, link, code or number.
        if s.contains("@") || s.contains("http") || s.contains("/") { return }
        var run = 0
        for ch in s { run = ch.isNumber ? run + 1 : 0; if run >= 4 { return } }

        profile.sentences += 1
        profile.words += wordCount
        if s.first?.isLowercase == true { profile.lowercaseStarts += 1 }
        if let last = s.last, !".!?".contains(last) { profile.noEndPunctuation += 1 }
        if s.contains("!") { profile.exclamations += 1 }
        if s.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) { profile.withEmoji += 1 }
        profile.samples.append(s)
        if profile.samples.count > 30 { profile.samples.removeFirst(profile.samples.count - 30) }
        if let data = try? JSONEncoder().encode(profile) { defaults.set(data, forKey: Self.key) }
    }

    /// Plain-language notes about your habits (shown in the app and given to the rewrite model).
    public func styleNotes() -> [String] {
        let n = Double(max(1, profile.sentences))
        guard profile.sentences >= 5 else { return [] }
        var notes: [String] = []
        notes.append(Double(profile.lowercaseStarts) / n > 0.5 ? "Usually starts sentences in lowercase" : "Usually capitalizes the start of sentences")
        notes.append(Double(profile.noEndPunctuation) / n > 0.5 ? "Usually leaves off the final period" : "Usually ends sentences with punctuation")
        let emoji = Double(profile.withEmoji) / n
        notes.append(emoji > 0.3 ? "Uses emoji often" : (emoji > 0.05 ? "Uses emoji sometimes" : "Rarely uses emoji"))
        if Double(profile.exclamations) / n > 0.3 { notes.append("Uses exclamation marks often") }
        let avg = Double(profile.words) / n
        notes.append(avg < 8 ? "Writes short sentences" : (avg < 16 ? "Writes medium-length sentences" : "Writes long sentences"))
        return notes
    }

    public func promptContext() -> String {
        let notes = styleNotes()
        guard !notes.isEmpty else { return "" }
        let examples = profile.samples.suffix(6).map { "- \($0)" }.joined(separator: "\n")
        return "\nThis user's habits: " + notes.joined(separator: "; ") + ".\nExamples of how they write:\n" + examples
    }

    public func reset() {
        profile = Profile()
        defaults.removeObject(forKey: Self.key)
    }
}

/// Remembers, per kind of text field, whether autocorrect should stay off there.
public final class FieldMemoryStore {

    public static let shared = FieldMemoryStore()

    private let defaults: UserDefaults
    private var off: Set<String> = []
    private var rejections: [String: Int] = [:]
    private static let offKey = "keyflow.fieldmemory.off.v1"
    private static let rejectKey = "keyflow.fieldmemory.rejects.v1"

    public init(defaults: UserDefaults = KeyFlowConstants.sharedDefaults) {
        self.defaults = defaults
        reload()
    }

    public func reload() {
        off = Set(defaults.stringArray(forKey: Self.offKey) ?? [])
        rejections = (defaults.dictionary(forKey: Self.rejectKey) as? [String: Int]) ?? [:]
    }

    public var rememberedFieldCount: Int { off.count }

    public func isAutocorrectOff(_ field: String) -> Bool { off.contains(field) }

    public func setAutocorrectOff(_ value: Bool, for field: String) {
        if value { off.insert(field) } else { off.remove(field) }
        rejections[field] = 0
        save()
    }

    /// A correction kept in this kind of field: it cancels out one earlier undo there, so only a run of
    /// undone corrections (not three spread over weeks) turns autocorrect off.
    public func noteAcceptance(_ field: String) {
        guard let r = rejections[field], r > 0 else { return }
        rejections[field] = r - 1
        save()
    }

    /// Counts an undone correction in this kind of field. After three, autocorrect turns off there.
    /// Returns true when this call turned it off.
    @discardableResult
    public func noteRejection(_ field: String) -> Bool {
        guard !off.contains(field) else { return false }
        rejections[field, default: 0] += 1
        let turnedOff = rejections[field]! >= 3
        if turnedOff { off.insert(field) }
        save()
        return turnedOff
    }

    public func reset() {
        off = []
        rejections = [:]
        save()
    }

    private func save() {
        defaults.set(Array(off), forKey: Self.offKey)
        defaults.set(rejections, forKey: Self.rejectKey)
    }
}
