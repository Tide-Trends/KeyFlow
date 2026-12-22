import Foundation
import UIKit
import Combine

public struct ClipboardItem: Codable, Equatable, Identifiable {
    public let id: UUID
    public let text: String
    public let timestamp: Date
    public var isPinned: Bool
    public let detectedOTP: String?

    public init(id: UUID = UUID(), text: String, timestamp: Date = Date(), isPinned: Bool = false, detectedOTP: String? = nil) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.isPinned = isPinned
        self.detectedOTP = detectedOTP
    }

    /// One trimmed line for chips and lists. `text` itself is the exact copied payload.
    public var compactPreview: String {
        // Only the start matters, so huge clips stay cheap to preview on every bar refresh.
        let head = text.drop(while: { $0.isWhitespace }).prefix(80)
        let singleLine = head.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if singleLine.count <= 26 && head.count < 80 { return singleLine }
        return String(singleLine.prefix(25)) + "…"
    }

    /// What the paste chip shows: a link as its site with the page under it, anything else as one run
    /// of text the chip can wrap onto a second line.
    public var chip: (title: String, detail: String?) {
        let head = text.drop(while: { $0.isWhitespace }).prefix(400)
        let line = head.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !line.contains(" "), line.lowercased().hasPrefix("http"), let url = URLComponents(string: line), let host = url.host, !host.isEmpty {
            let site = host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
            var page = url.path.split(separator: "/").joined(separator: "/")
            if let q = url.query, !q.isEmpty { page += "?" + (q.removingPercentEncoding ?? q) }
            return (site, page.isEmpty ? nil : page)
        }
        return (String(line.prefix(160)), nil)
    }
}

public final class ClipboardStore: ObservableObject {
    public static let shared = ClipboardStore()

    @Published public private(set) var items: [ClipboardItem] = []
    /// Exactly what the paste chip inserts (links already cleaned of trackers when that's on).
    @Published public private(set) var activeBannerText: String?
    @Published public private(set) var activeOTPCode: String?
    /// The pasteboard's `changeCount` when the chip's text was read from it, or nil when the text
    /// didn't come from the system pasteboard. `×` only clears the pasteboard if this still matches.
    public private(set) var activeBannerChangeCount: Int?

    private let defaults: UserDefaults
    private let pasteboard: UIPasteboard
    private var xClearsSystemClipboard = true
    private static let changeCountKey = "keyflow.clipboard.changecount"
    private static let bannerKey = "keyflow.clipboard.banner"
    private static let bannerChangeCountKey = "keyflow.clipboard.banner.changecount"
    private static let otpCodeKey = "keyflow.clipboard.otp.code"
    private static let otpTimestampKey = "keyflow.clipboard.otp.ts"
    private static let otpChangeCountKey = "keyflow.clipboard.otp.cc"
    /// Verification codes expire automatically after 10 minutes so old codes never linger in the bar.
    public static let otpTTL: TimeInterval = 600

    public init(defaults: UserDefaults = KeyFlowConstants.sharedDefaults, pasteboard: UIPasteboard = .general) {
        self.defaults = defaults
        self.pasteboard = pasteboard
        load()
        activeBannerChangeCount = defaults.object(forKey: Self.bannerChangeCountKey) as? Int
        loadActiveOTP()
    }

    /// Reloads clipboard history, banner, and active OTP from shared storage (syncs companion app edits).
    public func reload() {
        load()
        activeBannerText = defaults.string(forKey: Self.bannerKey)
        activeBannerChangeCount = defaults.object(forKey: Self.bannerChangeCountKey) as? Int
        loadActiveOTP()
    }

    private func loadActiveOTP(now: Date = Date()) {
        if let code = defaults.string(forKey: Self.otpCodeKey), !code.isEmpty {
            let ts = defaults.double(forKey: Self.otpTimestampKey)
            if ts == 0 || now.timeIntervalSince1970 - ts < Self.otpTTL {
                activeOTPCode = code
            } else {
                clearActiveOTP(clearSystemPasteboard: false)
            }
        } else {
            activeOTPCode = nil
        }
    }

    /// Reads the system pasteboard (when Full Access is granted) and syncs new entries into history + active paste pill + OTP pill.
    ///
    /// iOS may ask "would like to paste from…" and the read waits for the answer. With `onLoaded`, newly copied
    /// text is read in the background, so the keyboard never freezes behind that question; `onLoaded` then runs on
    /// the main thread. Without it the text is there on return.
    public func refreshFromSystemPasteboard(settings: KeyFlowSettings, onLoaded: (() -> Void)? = nil) {
        xClearsSystemClipboard = settings.clipboardXClearsSystemClipboard
        load()
        pruneExpired(settings: settings)
        loadActiveOTP()

        // Check if an iOS Shortcut pushed an OTP code directly via URL/App Group
        if settings.smartOTPAutofillPillEnabled,
           let extOTP = defaults.string(forKey: KeyFlowConstants.externalOTPKey),
           !extOTP.isEmpty {
            storeActiveOTP(extOTP, pasteboardChangeCount: nil)
        } else if !settings.smartOTPAutofillPillEnabled {
            activeOTPCode = nil
        }

        // Reading the clipboard makes iOS show a "pasted from" banner, so only read it when it changed.
        let changeCount = pasteboard.changeCount
        let mustReadNow = onLoaded == nil && pendingRead == changeCount
        if changeCount == defaults.integer(forKey: Self.changeCountKey), !mustReadNow {
            activeBannerText = settings.persistentClipboardPastePillEnabled ? defaults.string(forKey: Self.bannerKey) : nil
            return
        }
        defaults.set(changeCount, forKey: Self.changeCountKey)

        guard let onLoaded else {
            pendingRead = nil
            finishRead(pasteboard.hasStrings ? pasteboard.string : nil, settings: settings, changeCount: changeCount)
            return
        }
        // Don't offer the previous clip while the new one is on its way.
        clearBanner()
        guard pasteboard.hasStrings else { return }
        pendingRead = changeCount
        DispatchQueue.global(qos: .userInitiated).async { [weak self, pasteboard] in
            let raw = pasteboard.string
            DispatchQueue.main.async {
                // Something newer was copied, or a direct read already got it.
                guard let self, self.pendingRead == changeCount else { return }
                self.pendingRead = nil
                self.finishRead(raw, settings: settings, changeCount: changeCount)
                onLoaded()
            }
        }
    }

    /// The change count of a clip being read in the background.
    private var pendingRead: Int?

    private func finishRead(_ raw: String?, settings: KeyFlowSettings, changeCount: Int) {
        guard let raw,
              case let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.hasPrefix(KeyFlowConstants.syncPasteboardPrefix) else {
            clearBanner()
            return
        }
        ingestText(raw, settings: settings, pasteboardChangeCount: changeCount)
    }

    /// Ingests text (from the system pasteboard, the keyboard's own Copy/Cut, or a test harness) into
    /// history, the paste chip and the OTP detector. The text is stored exactly as copied; pass the
    /// pasteboard's `changeCount` when the text was just read from (or written to) the pasteboard.
    public func ingestText(_ raw: String, settings: KeyFlowSettings, pasteboardChangeCount: Int? = nil) {
        xClearsSystemClipboard = settings.clipboardXClearsSystemClipboard
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let payload = settings.stripLinkTrackers ? LinkTrackerStripper.strip(in: raw) : raw

        let otp = settings.smartOTPAutofillPillEnabled ? Self.extractOTPCode(from: trimmed) : nil
        if let otp = otp {
            storeActiveOTP(otp, pasteboardChangeCount: pasteboardChangeCount)
        }

        // Every ingest is a fresh copy, so it brings the chip back even if the same text was dismissed.
        activeBannerText = settings.persistentClipboardPastePillEnabled ? payload : nil
        activeBannerChangeCount = pasteboardChangeCount
        defaults.set(payload, forKey: Self.bannerKey)
        if let pasteboardChangeCount {
            defaults.set(pasteboardChangeCount, forKey: Self.bannerChangeCountKey)
        } else {
            defaults.removeObject(forKey: Self.bannerChangeCountKey)
        }

        guard settings.clipboardHistoryEnabled else { return }

        if let existingIdx = items.firstIndex(where: { $0.text == payload }) {
            let existing = items.remove(at: existingIdx)
            let updated = ClipboardItem(
                id: existing.id,
                text: existing.text,
                timestamp: Date(),
                isPinned: existing.isPinned,
                detectedOTP: otp ?? existing.detectedOTP
            )
            items.insert(updated, at: 0)
        } else {
            let newItem = ClipboardItem(text: payload, detectedOTP: otp)
            items.insert(newItem, at: 0)
        }

        enforceLimit(settings.clipboardMaxHistoryCount)
        sortPinnedFirst()
        save()
    }

    /// Puts text on the system pasteboard and shows it in the chip/history, remembering the new
    /// `changeCount` so the chip's `×` can clear it later.
    public func copyToPasteboard(_ text: String, settings: KeyFlowSettings) {
        pasteboard.string = text
        pendingRead = nil
        let changeCount = pasteboard.changeCount
        // Our own write: no need to read it back (and trigger the paste banner) on the next refresh.
        defaults.set(changeCount, forKey: Self.changeCountKey)
        ingestText(text, settings: settings, pasteboardChangeCount: changeCount)
    }

    /// The text to insert for a history item (links cleaned of trackers when that's on).
    public static func pastePayload(_ text: String, settings: KeyFlowSettings) -> String {
        settings.stripLinkTrackers ? LinkTrackerStripper.strip(in: text) : text
    }

    /// Dismisses the persistent paste chip (`×` button) using `settings.clipboardXClearsSystemClipboard`.
    @discardableResult
    public func dismissActiveClipboardPill(settings: KeyFlowSettings) -> Bool {
        xClearsSystemClipboard = settings.clipboardXClearsSystemClipboard
        return dismissActiveClipboardPill(clearSystemPasteboard: true)
    }

    /// Dismisses the persistent paste chip (`×` button). The system pasteboard is cleared only when
    /// `clearSystemPasteboard` is true, the "× clears clipboard" setting is on, and nothing new has been
    /// copied since the chip's text was read; otherwise only the chip goes away.
    /// Returns whether the system pasteboard was cleared.
    @discardableResult
    public func dismissActiveClipboardPill(clearSystemPasteboard: Bool = true) -> Bool {
        let chipChangeCount = activeBannerChangeCount
        let otpCC = defaults.object(forKey: Self.otpChangeCountKey) as? Int
        clearBanner()
        if let chipChangeCount, let otpCC, chipChangeCount == otpCC {
            clearActiveOTP(clearSystemPasteboard: false)
        }
        guard clearSystemPasteboard, xClearsSystemClipboard,
              let chipChangeCount, pasteboard.changeCount == chipChangeCount else { return false }
        pasteboard.items = []
        // Our own write: don't read the now-empty pasteboard back in.
        defaults.set(pasteboard.changeCount, forKey: Self.changeCountKey)
        return true
    }

    /// Clears the active OTP suggestion pill (called after one-tap paste or press-and-hold dismiss).
    /// When `clearSystemPasteboard` is true, also clears the clipboard pill & system pasteboard if they
    /// still hold that OTP so it cannot reappear on the next keyboard open.
    @discardableResult
    public func clearActiveOTP(clearSystemPasteboard: Bool = false) -> Bool {
        let otpCC = defaults.object(forKey: Self.otpChangeCountKey) as? Int
        let bannerCC = activeBannerChangeCount
        activeOTPCode = nil
        defaults.removeObject(forKey: KeyFlowConstants.externalOTPKey)
        defaults.removeObject(forKey: Self.otpCodeKey)
        defaults.removeObject(forKey: Self.otpTimestampKey)
        defaults.removeObject(forKey: Self.otpChangeCountKey)

        if clearSystemPasteboard, let otpCC {
            if bannerCC == otpCC { clearBanner() }
            if xClearsSystemClipboard && pasteboard.changeCount == otpCC {
                pasteboard.items = []
                defaults.set(pasteboard.changeCount, forKey: Self.changeCountKey)
                return true
            }
        }
        return false
    }

    private func storeActiveOTP(_ code: String, pasteboardChangeCount: Int?) {
        activeOTPCode = code
        defaults.set(code, forKey: Self.otpCodeKey)
        defaults.set(Date().timeIntervalSince1970, forKey: Self.otpTimestampKey)
        if let pasteboardChangeCount {
            defaults.set(pasteboardChangeCount, forKey: Self.otpChangeCountKey)
        } else {
            defaults.removeObject(forKey: Self.otpChangeCountKey)
        }
    }

    /// Stores an OTP code pushed from an iOS Shortcut Automation (`keyflow://otp?code=...`).
    public func storeExternalOTP(_ code: String) {
        let cleaned = Self.extractOTPCode(from: code) ?? code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        defaults.set(cleaned, forKey: KeyFlowConstants.externalOTPKey)
        storeActiveOTP(cleaned, pasteboardChangeCount: nil)
    }

    public func togglePin(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isPinned.toggle()
        sortPinnedFirst()
        save()
    }

    public func delete(_ id: UUID) {
        if let removed = items.first(where: { $0.id == id }), removed.text == currentBannerText {
            clearBanner()
        }
        items.removeAll { $0.id == id }
        save()
    }

    /// Clears unpinned history, and the paste chip with it unless the chip's clip is pinned.
    public func clearUnpinnedHistory() {
        if let banner = currentBannerText, !items.contains(where: { $0.isPinned && $0.text == banner }) {
            clearBanner()
        }
        items.removeAll { !$0.isPinned }
        save()
    }

    public func clearAllHistory() {
        items.removeAll()
        clearBanner()
        activeOTPCode = nil
        defaults.removeObject(forKey: KeyFlowConstants.clipboardStorageKey)
        defaults.removeObject(forKey: KeyFlowConstants.externalOTPKey)
    }

    /// The chip's clip, even when the chip itself is hidden by settings.
    private var currentBannerText: String? {
        activeBannerText ?? defaults.string(forKey: Self.bannerKey)
    }

    /// Removes the chip and its persisted copy. The last-read `changeCount` is kept, so the same
    /// clipboard isn't read back in and the old clip doesn't reappear.
    private func clearBanner() {
        activeBannerText = nil
        activeBannerChangeCount = nil
        defaults.removeObject(forKey: Self.bannerKey)
        defaults.removeObject(forKey: Self.bannerChangeCountKey)
    }

    // MARK: - Smart OTP / Verification Code Extractor

    private static let bareOTPRegex = try? NSRegularExpression(pattern: "^(\\d{4,8}|\\d{3}[-\\s]\\d{3})$")
    private static let gCodeOTPRegex = try? NSRegularExpression(pattern: "\\bG-(\\d{4,8})\\b")
    private static let hyphenOTPRegex = try? NSRegularExpression(pattern: "\\b(\\d{3}-\\d{3})\\b")
    private static let digitsOTPRegex = try? NSRegularExpression(pattern: "\\b(\\d{4,8})\\b")

    /// Detects 4–8 digit verification codes from SMS/email text (e.g., "Your Apple code is 482910", "G-918273", "123-456", or bare "482910").
    public static func extractOTPCode(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 260 else { return nil }

        // Case 1: Pure numeric code (4-8 digits) or hyphenated 3-3 / 4-4 code
        // Ignore bare 4-digit calendar years (1900-2099) so copying "2026" doesn't show a false OTP pill.
        if let bare = firstMatch(in: trimmed, regex: bareOTPRegex) {
            let digitsOnly = bare.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
            if digitsOnly.count == 4, !bare.contains("-"), !bare.contains(" "),
               let year = Int(digitsOnly), (1900...2099).contains(year) {
                return nil
            }
            return digitsOnly
        }

        // Case 2: Contextual SMS / Email message mentioning verification / login / OTP / passcode / security code
        let lower = trimmed.lowercased()
        let otpKeywords = ["code", "otp", "verify", "verification", "passcode", "pin", "login", "sign in", "sign-in", "2fa", "security", "authenticate", "one-time", "g-"]
        guard otpKeywords.contains(where: { lower.contains($0) }) else {
            return nil
        }

        // Match G-123456 or 4-8 digit sequence
        if let gCode = firstMatch(in: trimmed, regex: gCodeOTPRegex, captureGroup: 1) {
            return gCode
        }
        if let hyphenCode = firstMatch(in: trimmed, regex: hyphenOTPRegex, captureGroup: 1) {
            return hyphenCode.replacingOccurrences(of: "-", with: "")
        }
        if let digits = firstMatch(in: trimmed, regex: digitsOTPRegex, captureGroup: 1) {
            return digits
        }

        return nil
    }

    private static func firstMatch(in text: String, regex: NSRegularExpression?, captureGroup: Int = 0) -> String? {
        guard let regex else { return nil }
        let range = NSRange(location: 0, length: text.utf16.count)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              captureGroup < match.numberOfRanges,
              let swiftRange = Range(match.range(at: captureGroup), in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }

    // MARK: - Persistence

    private func pruneExpired(settings: KeyFlowSettings) {
        guard let ttl = settings.clipboardAutoExpire.seconds else { return }
        let cutoff = Date().addingTimeInterval(-ttl)
        let before = items.count
        items.removeAll { !$0.isPinned && $0.timestamp < cutoff }
        if items.count != before { save() }
    }

    private func enforceLimit(_ maxCount: Int) {
        let clamped = max(5, maxCount)
        while items.count > clamped {
            if let lastUnpinned = items.lastIndex(where: { !$0.isPinned }) {
                items.remove(at: lastUnpinned)
            } else {
                items.removeLast()
            }
        }
    }

    private func sortPinnedFirst() {
        let pinned = items.filter(\.isPinned).sorted { $0.timestamp > $1.timestamp }
        let unpinned = items.filter { !$0.isPinned }.sorted { $0.timestamp > $1.timestamp }
        items = pinned + unpinned
    }

    private func load() {
        guard let data = defaults.data(forKey: KeyFlowConstants.clipboardStorageKey),
              let decoded = try? JSONDecoder().decode([ClipboardItem].self, from: data) else {
            items = []
            return
        }
        items = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        defaults.set(data, forKey: KeyFlowConstants.clipboardStorageKey)
    }
}

/// Removes tracking parameters from links (utm_*, fbclid, Spotify/YouTube `si`, X `s`/`t`, …).
/// Every other query item, its exact encoding, and the fragment are kept, as is all text around links.
public enum LinkTrackerStripper {

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    /// Clips longer than this are pasted untouched rather than scanned for links.
    private static let maxScanLength = 20_000

    /// Cleans every web link inside `text`.
    public static func strip(in text: String) -> String {
        guard text.contains("?"), text.utf16.count <= maxScanLength, let detector else { return text }
        let ns = text as NSString
        let matches = detector.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        let out = NSMutableString(string: ns)
        for match in matches.reversed() {
            guard let scheme = match.url?.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
            let original = ns.substring(with: match.range)
            let cleaned = cleanURL(original)
            if cleaned != original { out.replaceCharacters(in: match.range, with: cleaned) }
        }
        return out as String
    }

    /// Cleans a single link string. Works with or without a scheme ("x.com/a?s=20").
    public static func cleanURL(_ link: String) -> String {
        guard let q = link.firstIndex(of: "?") else { return link }
        // A "?" inside the fragment isn't a query.
        if let hash = link.firstIndex(of: "#"), hash < q { return link }
        let base = link[..<q]
        let afterQ = link.index(after: q)
        let fragmentStart = link[afterQ...].firstIndex(of: "#") ?? link.endIndex
        let query = link[afterQ..<fragmentStart]
        let fragment = link[fragmentStart...]
        let host = hostName(of: base)

        let items = query.split(separator: "&", omittingEmptySubsequences: false)
        let kept = items.filter { !isTracker($0, host: host) }
        guard kept.count != items.count else { return link }
        let rebuilt = kept.filter { !$0.isEmpty }.joined(separator: "&")
        return String(base) + (rebuilt.isEmpty ? "" : "?" + rebuilt) + fragment
    }

    private static func isTracker(_ item: Substring, host: String) -> Bool {
        let eq = item.firstIndex(of: "=") ?? item.endIndex
        let name = item[..<eq].lowercased()
        let value = eq < item.endIndex ? item[item.index(after: eq)...].lowercased() : ""
        if name.hasPrefix("utm_") { return true }
        switch name {
        case "fbclid", "gclid", "igsh", "igshid", "ref_src":
            return true
        case "feature":
            // Only YouTube uses feature=share as a pure tracker; elsewhere it can change what a link opens.
            return (value == "share" || value == "shared") && ["youtube.com", "youtu.be"].contains { matches(host, $0) }
        case "si":
            return ["spotify.com", "spotify.link", "youtube.com", "youtu.be"].contains { matches(host, $0) }
        case "s", "t":
            return matches(host, "x.com") || matches(host, "twitter.com")
        default:
            return false
        }
    }

    private static func matches(_ host: String, _ domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    private static func hostName(of base: Substring) -> String {
        var rest = base
        if let scheme = rest.range(of: "://") { rest = rest[scheme.upperBound...] }
        let end = rest.firstIndex(where: { $0 == "/" || $0 == "#" }) ?? rest.endIndex
        var host = rest[..<end]
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        if let colon = host.firstIndex(of: ":") { host = host[..<colon] }
        return host.lowercased()
    }
}
