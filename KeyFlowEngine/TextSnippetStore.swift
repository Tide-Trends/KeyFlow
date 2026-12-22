import Foundation
import Combine

public struct TextSnippet: Codable, Equatable, Identifiable {
    public let id: UUID
    public var shortcut: String
    public var expansion: String

    public init(id: UUID = UUID(), shortcut: String, expansion: String) {
        self.id = id
        self.shortcut = shortcut
        self.expansion = expansion
    }
}

public final class TextSnippetStore: ObservableObject {
    public static let shared = TextSnippetStore()

    @Published public private(set) var snippets: [TextSnippet] = []
    private var lookup: [String: String] = [:]
    private let defaults: UserDefaults

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none; return f
    }()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short; return f
    }()

    public init(defaults: UserDefaults = KeyFlowConstants.sharedDefaults) {
        self.defaults = defaults
        load()
    }

    public func reload() {
        load()
    }

    public func expansion(for typedWord: String, settings: KeyFlowSettings) -> String? {
        guard settings.textSnippetsEnabled, !lookup.isEmpty else { return nil }
        guard let raw = lookup[typedWord.lowercased()] else { return nil }
        return Self.resolve(
            raw,
            clipboard: ClipboardStore.shared.activeBannerText ?? "",
            profile: AutoFillProfileStore.shared.profile,
            email: HideMyEmailStore.shared.personalEmails.first
        )
    }

    /// Fills in {date}, {tomorrow}, {time}, {clipboard}, {name}, {first}, {email}, {phone}, and {address}.
    public static func resolve(
        _ text: String,
        clipboard: String,
        now: Date = Date(),
        profile: AutoFillProfile? = nil,
        email: String? = nil
    ) -> String {
        guard text.contains("{") else { return text }
        var out = text
        if out.contains("{date}") { out = out.replacingOccurrences(of: "{date}", with: dateFormatter.string(from: now)) }
        if out.contains("{tomorrow}"), let tmrw = Calendar.current.date(byAdding: .day, value: 1, to: now) {
            out = out.replacingOccurrences(of: "{tomorrow}", with: dateFormatter.string(from: tmrw))
        }
        if out.contains("{time}") { out = out.replacingOccurrences(of: "{time}", with: timeFormatter.string(from: now)) }
        if out.contains("{clipboard}") { out = out.replacingOccurrences(of: "{clipboard}", with: clipboard) }
        if let p = profile {
            if out.contains("{name}") && !p.fullName.isEmpty { out = out.replacingOccurrences(of: "{name}", with: p.fullName) }
            if out.contains("{first}") && !p.givenName.isEmpty { out = out.replacingOccurrences(of: "{first}", with: p.givenName) }
            if out.contains("{phone}") && !p.phone.isEmpty { out = out.replacingOccurrences(of: "{phone}", with: p.phone) }
            if out.contains("{address}") && !p.fullAddress.isEmpty { out = out.replacingOccurrences(of: "{address}", with: p.fullAddress) }
        }
        if let email, !email.isEmpty, out.contains("{email}") {
            out = out.replacingOccurrences(of: "{email}", with: email)
        }
        return out
    }

    public func addSnippet(shortcut: String, expansion: String) {
        let s = shortcut.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = expansion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !e.isEmpty else { return }
        snippets.removeAll { $0.shortcut.lowercased() == s.lowercased() }
        snippets.insert(TextSnippet(shortcut: s, expansion: e), at: 0)
        rebuildLookup()
        save()
    }

    public func updateSnippet(_ id: UUID, shortcut: String, expansion: String) {
        let s = shortcut.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = expansion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !e.isEmpty else { return }
        if let idx = snippets.firstIndex(where: { $0.id == id }) {
            snippets[idx] = TextSnippet(id: id, shortcut: s, expansion: e)
            rebuildLookup()
            save()
        } else {
            addSnippet(shortcut: s, expansion: e)
        }
    }

    public func deleteSnippet(_ id: UUID) {
        snippets.removeAll { $0.id == id }
        rebuildLookup()
        save()
    }

    public func replaceAll(_ newSnippets: [TextSnippet]) {
        snippets = newSnippets
        rebuildLookup()
        save()
    }

    private func rebuildLookup() {
        var map: [String: String] = [:]
        map.reserveCapacity(snippets.count)
        for s in snippets {
            map[s.shortcut.lowercased()] = s.expansion
        }
        lookup = map
    }

    private func load() {
        if let data = defaults.data(forKey: KeyFlowConstants.snippetsStorageKey),
           let decoded = try? JSONDecoder().decode([TextSnippet].self, from: data) {
            snippets = decoded
        } else {
            snippets = [
                TextSnippet(shortcut: "omw", expansion: "On my way!"),
                TextSnippet(shortcut: "shrug", expansion: "¯\\_(ツ)_/¯"),
                TextSnippet(shortcut: "tyvm", expansion: "Thank you so much!")
            ]
            save()
        }
        rebuildLookup()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(snippets) else { return }
        defaults.set(data, forKey: KeyFlowConstants.snippetsStorageKey)
    }
}
