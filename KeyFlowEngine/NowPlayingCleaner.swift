import Foundation
import MediaPlayer

public struct NowPlayingTrack: Codable, Equatable {
    public let title: String
    public let artist: String
    public let source: String
    public let updatedAt: Date

    public init(title: String, artist: String, source: String = "System Music", updatedAt: Date = Date()) {
        self.title = title
        self.artist = artist
        self.source = source
        self.updatedAt = updatedAt
    }
}

/// Formats currently playing song + artist into clean, tab-search-ready queries
/// (e.g., "Like I'm Gonna Lose You (feat. John Legend)" by "Meghan Trainor" -> "like im gonna lose you meghan trainor").
public final class NowPlayingCleaner {

    public static let shared = NowPlayingCleaner()

    private let defaults: UserDefaults
    private var lastProbe: (id: MPMediaEntityPersistentID, position: TimeInterval, at: Date)?
    private static let lastSeenPlayingKey = "keyflow.nowplaying.lastseen.v1"
    /// The last `currentTrack()` found a song whose playback state can't be trusted yet: looking
    /// again in a moment settles it.
    public private(set) var unsureAboutPlayback = false

    public init(defaults: UserDefaults = KeyFlowConstants.sharedDefaults) {
        self.defaults = defaults
    }

    /// Reads the currently playing track from either Apple Music (`MPMusicPlayerController.systemMusicPlayer`)
    /// or the App Group external sync slot (populated by an iOS Shortcut for Spotify / YouTube Music / Ultimate Guitar).
    public func currentTrack() -> NowPlayingTrack? {
        // 1. Apple Music. Its playback state is often stale or wrong when read from another process
        // ("paused" while it plays): a playback position that moved since the last look also means
        // playing, and a song seen playing in the last 20 minutes still counts (paused to type).
        unsureAboutPlayback = false
        let player = MPMusicPlayerController.systemMusicPlayer
        if let item = player.nowPlayingItem, let title = item.title, !title.isEmpty {
            let id = item.persistentID
            let now = Date()
            let position = player.currentPlaybackTime
            let state = player.playbackState
            var playing = state == .playing || state == .seekingForward || state == .seekingBackward
            if !playing, let probe = lastProbe, probe.id == id, position.isFinite, probe.position.isFinite,
               abs(position - probe.position) > 0.05, now.timeIntervalSince(probe.at) < 30 {
                playing = true
            }
            if !playing, lastProbe?.id != id || now.timeIntervalSince(lastProbe?.at ?? .distantPast) > 5 {
                // One more look in a moment tells whether the position is moving.
                unsureAboutPlayback = true
            }
            lastProbe = (id, position, now)
            if playing {
                defaults.set(["id": String(id), "at": now.timeIntervalSince1970], forKey: Self.lastSeenPlayingKey)
            }
            let seen = defaults.dictionary(forKey: Self.lastSeenPlayingKey)
            let recentlyPlaying = (seen?["id"] as? String) == String(id)
                && now.timeIntervalSince1970 - ((seen?["at"] as? Double) ?? 0) < 20 * 60
            if playing || recentlyPlaying {
                return NowPlayingTrack(title: title, artist: item.artist ?? "", source: "Apple Music")
            }
        }

        // 2. Check App Group synced track (valid for 2 hours, e.g., from iOS Shortcuts automation for Spotify/UG)
        if let data = defaults.data(forKey: KeyFlowConstants.externalNowPlayingKey),
           let saved = try? JSONDecoder().decode(NowPlayingTrack.self, from: data),
           Date().timeIntervalSince(saved.updatedAt) < 7200,
           !saved.title.isEmpty {
            return saved
        }

        return nil
    }

    /// Saves a track pushed via URL scheme (`keyflow://nowplaying?title=...&artist=...`) or manual test in Companion App.
    public func saveExternalTrack(title: String, artist: String, source: String = "Shortcut Sync") {
        let track = NowPlayingTrack(title: title, artist: artist, source: source, updatedAt: Date())
        if let data = try? JSONEncoder().encode(track) {
            defaults.set(data, forKey: KeyFlowConstants.externalNowPlayingKey)
        }
    }

    public func clearExternalTrack() {
        defaults.removeObject(forKey: KeyFlowConstants.externalNowPlayingKey)
    }

    /// Determines whether the Now Playing quick-paste pill should appear for the active text field.
    public func shouldShowPill(
        returnKeyType: UIReturnKeyType,
        settings: KeyFlowSettings
    ) -> Bool {
        pillTrack(returnKeyType: returnKeyType, settings: settings) != nil
    }

    /// Returns the track to show in the Now Playing pill (reading system music player once instead of twice).
    public func pillTrack(
        returnKeyType: UIReturnKeyType,
        settings: KeyFlowSettings
    ) -> NowPlayingTrack? {
        guard settings.nowPlayingPasteEnabled else { return nil }
        switch settings.nowPlayingActivationMode {
        case .wheneverPlaying:
            return currentTrack()
        case .searchFieldsOnly:
            guard returnKeyType == .search || returnKeyType == .google || returnKeyType == .go || returnKeyType == .yahoo else { return nil }
            return currentTrack()
        case .manualShortcutOnly:
            guard let track = currentTrack(), track.source != "Apple Music" else { return nil }
            return track
        }
    }

    private static let byWordMidRegex = try? NSRegularExpression(pattern: "\\s+\\bby\\b\\s+", options: [.caseInsensitive])
    private static let remasterSuffixRegex = try? NSRegularExpression(
        pattern: "\\s*[-–—]\\s*(?:\\d{4}\\s+)?(remaster(ed)?|radio edit|acoustic|live|single version|album version|deluxe|bonus track|explicit|clean|mono|stereo|demo|edit|version|mix|remix|from .*).*$",
        options: [.caseInsensitive]
    )
    private static let featuringRegex = try? NSRegularExpression(pattern: "\\s+\\b(feat\\.?|ft\\.?|featuring|with)\\b\\s+.*$", options: [.caseInsensitive])
    private static let leadingByRegex = try? NSRegularExpression(pattern: "^\\s*\\bby\\b\\s+", options: [.caseInsensitive])
    private static let nonWordRegex = try? NSRegularExpression(pattern: "[^\\p{L}\\p{N}\\s]", options: [])
    private static let whitespaceRegex = try? NSRegularExpression(pattern: "\\s+", options: [])

    /// Cleans a combined string like `"Like I'm Gonna Lose You (feat. John Legend) by Meghan Trainor"`
    /// OR separate title & artist strings according to the user's exact toggle settings.
    public static func format(
        title: String,
        artist: String = "",
        settings: KeyFlowSettings = KeyFlowSettings()
    ) -> String {
        var cleanedTitle = title
        var cleanedArtist = artist

        // If user passed combined "Song Title by Artist" in title with empty artist, handle seamlessly
        if cleanedArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && settings.nowPlayingStripByWord {
            cleanedTitle = replaceRegex(cleanedTitle, regex: byWordMidRegex, with: " ")
        }

        // 1. Strip parentheses (...) and brackets [...]
        if settings.nowPlayingStripParenthesesAndBrackets {
            cleanedTitle = stripBalancedDelimiters(cleanedTitle, open: "(", close: ")")
            cleanedTitle = stripBalancedDelimiters(cleanedTitle, open: "[", close: "]")
            cleanedArtist = stripBalancedDelimiters(cleanedArtist, open: "(", close: ")")
            cleanedArtist = stripBalancedDelimiters(cleanedArtist, open: "[", close: "]")
        }

        // 2. Strip trailing remaster / edition suffixes (e.g. "- Remastered 2011", "- 2013 Remaster", "- Acoustic Version", "- Live")
        if settings.nowPlayingStripRemasterSuffixes {
            cleanedTitle = replaceRegex(cleanedTitle, regex: remasterSuffixRegex, with: "")
        }

        // 3. Strip standalone featuring clauses outside parens (e.g. "feat. John Legend", "ft. Drake", "featuring ...")
        if settings.nowPlayingStripFeaturingClauses {
            cleanedTitle = replaceRegex(cleanedTitle, regex: featuringRegex, with: "")
            cleanedArtist = replaceRegex(cleanedArtist, regex: featuringRegex, with: "")
        }

        // 4. Strip leading "by " on artist if present
        if settings.nowPlayingStripByWord {
            cleanedArtist = replaceRegex(cleanedArtist, regex: leadingByRegex, with: "")
        }

        var combined = settings.nowPlayingIncludeArtist && !cleanedArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "\(cleanedTitle) \(cleanedArtist)"
            : cleanedTitle

        // 5. Strip apostrophes & punctuation (e.g., "I'm" -> "im", "Don't" -> "dont", "&" -> " ")
        if settings.nowPlayingStripPunctuationAndApostrophes {
            // Remove apostrophes inside words without inserting spaces ("I'm" -> "Im")
            combined = combined
                .replacingOccurrences(of: "’", with: "")
                .replacingOccurrences(of: "'", with: "")
                .replacingOccurrences(of: "`", with: "")
            // Replace remaining punctuation with spaces
            combined = replaceRegex(combined, regex: nonWordRegex, with: " ")
        }

        // 6. Collapse whitespace
        combined = replaceRegex(combined, regex: whitespaceRegex, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 7. Lowercase if toggled
        if settings.nowPlayingLowercaseOutput {
            combined = combined.lowercased()
        }

        return combined
    }

    /// The song as the bar shows it: the title without "(feat. …)" or "- Remastered", and the artist when
    /// it is part of what gets inserted. Names keep their capitals and punctuation, so they stay readable.
    public static func display(title: String, artist: String, settings: KeyFlowSettings) -> (title: String, artist: String?) {
        var s = settings
        s.nowPlayingLowercaseOutput = false
        s.nowPlayingStripPunctuationAndApostrophes = false
        s.nowPlayingIncludeArtist = false
        s.nowPlayingStripByWord = false
        let clean = format(title: title, settings: s)
        let by = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return (clean.isEmpty ? title : clean, settings.nowPlayingIncludeArtist && !by.isEmpty ? by : nil)
    }

    private static func stripBalancedDelimiters(_ input: String, open: Character, close: Character) -> String {
        var output = ""
        var depth = 0
        for ch in input {
            if ch == open {
                depth += 1
            } else if ch == close {
                if depth > 0 { depth -= 1 }
            } else if depth == 0 {
                output.append(ch)
            }
        }
        return output
    }

    private static func replaceRegex(_ input: String, regex: NSRegularExpression?, with replacement: String) -> String {
        guard let regex else { return input }
        let range = NSRange(location: 0, length: input.utf16.count)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: replacement)
    }
}
