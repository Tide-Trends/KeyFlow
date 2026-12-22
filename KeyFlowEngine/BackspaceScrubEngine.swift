import Foundation
import CoreGraphics

public enum BackspaceScrubAction: Equatable {
    case none
    case delete(Int)
    case insert(String)
}

public enum ScrubGranularity: Equatable {
    case character
    case word
    case sentence
}

public struct BackspaceScrubStatus: Equatable {
    public let deletedCharacters: Int
    public let deletedWords: Int
    public let clearedAll: Bool
    public let granularity: ScrubGranularity
    public let isRestoring: Bool
}

public struct BackspaceScrubResult: Equatable {
    public let wordsDeletedCount: Int
    public let deletedFullText: String
    public let singleDeletedWord: String?
}

/// Drag-from-Backspace editing.
///
/// Moving left deletes; speed picks the unit:
/// - slow: letter by letter
/// - medium: word by word
/// - fast: sentence by sentence
/// - a fast sweep into the left edge clears everything before the cursor.
///
/// Moving back right (finger still down) restores text proportionally to the distance travelled
/// toward the right edge, so restoring a whole paragraph takes a full swipe back across. Faster
/// movement restores in bigger chunks; reaching the right edge restores everything.
public final class BackspaceScrubEngine {

    public private(set) var isActive = false
    public private(set) var status = BackspaceScrubStatus(deletedCharacters: 0, deletedWords: 0, clearedAll: false, granularity: .character, isRestoring: false)

    private var original: [Character] = []
    private var deleted = 0

    private var canvasWidth: CGFloat = 390
    private var lastX: CGFloat = 0
    private var lastTimestamp: TimeInterval = 0
    private var smoothedSpeed: CGFloat = 0
    private var peakLeftSpeed: CGFloat = 0
    private var leftAccumulator: CGFloat = 0
    private var movingRight = false
    private var restoreAnchorX: CGFloat = 0
    private var restoreAnchorDeleted = 0
    private var restoreProgress: CGFloat = 0
    private var granularity: ScrubGranularity = .character
    private var clearedAll = false

    public init() {}

    /// Starts scrubbing once the finger has moved left off the Backspace key.
    /// - Parameter alreadyDeletedSuffix: the character the initial Backspace tap already removed.
    public func beginSession(textBeforeCursorNow: String, alreadyDeletedSuffix: String = "", startX: CGFloat, canvasWidth: CGFloat, timestamp: TimeInterval) {
        original = Array(textBeforeCursorNow + alreadyDeletedSuffix)
        deleted = alreadyDeletedSuffix.count
        self.canvasWidth = max(120, canvasWidth)
        lastX = startX
        lastTimestamp = timestamp
        smoothedSpeed = 0
        peakLeftSpeed = 0
        leftAccumulator = 0
        movingRight = false
        restoreProgress = 0
        granularity = .character
        clearedAll = false
        isActive = true
        updateStatus()
    }

    public func updateDrag(x: CGFloat, timestamp: TimeInterval, settings: KeyFlowSettings) -> BackspaceScrubAction {
        guard isActive else { return .none }
        let dx = x - lastX
        let dt = CGFloat(max(0.004, timestamp - lastTimestamp))
        guard abs(dx) > 0.01 else { return .none }
        let speed = abs(dx) / dt
        smoothedSpeed = smoothedSpeed == 0 ? speed : smoothedSpeed * 0.55 + speed * 0.45
        lastX = x
        lastTimestamp = timestamp

        let before = deleted
        let edgeZone = max(22, canvasWidth * 0.07)
        let accel = settings.backspaceAccelerationEnabled

        if dx < 0 {
            movingRight = false
            restoreProgress = 0
            peakLeftSpeed = max(peakLeftSpeed, smoothedSpeed)
            leftAccumulator += -dx

            granularity = smoothedSpeed < 240 ? .character : ((accel && smoothedSpeed >= 950) ? .sentence : .word)
            let step: CGFloat
            switch granularity {
            case .character: step = 9
            case .word: step = CGFloat(max(14, settings.backspaceScrubStepPoints))
            case .sentence: step = 34
            }
            while leftAccumulator >= step && deleted < original.count {
                leftAccumulator -= step
                deleted = nextDeletedCount(from: deleted, unit: granularity)
            }
            if settings.backspaceLeftEdgeClearAllEnabled && x <= edgeZone && (!accel || peakLeftSpeed >= 650) {
                deleted = original.count
                clearedAll = true
            }
            restoreAnchorX = x
            restoreAnchorDeleted = deleted
        } else if settings.backspaceScrubRightRestoreEnabled && deleted > 0 {
            if !movingRight {
                movingRight = true
                restoreAnchorX = x - dx
                restoreAnchorDeleted = deleted
                restoreProgress = 0
                leftAccumulator = 0
            }
            let rightEdge = canvasWidth - edgeZone
            let span = max(40, rightEdge - restoreAnchorX)
            let boost: CGFloat = accel ? 1 + max(0, smoothedSpeed - 350) / 650 : 1
            restoreProgress = min(1, restoreProgress + (dx / span) * boost)
            if x >= rightEdge { restoreProgress = 1 }

            var target = restoreAnchorDeleted - Int((CGFloat(restoreAnchorDeleted) * restoreProgress).rounded(.down))
            if restoreProgress >= 1 { target = 0 }
            granularity = smoothedSpeed < 240 ? .character : .word
            if granularity == .word && target > 0 { target = snapRestoreToWord(target) }
            deleted = min(deleted, max(0, target))
            if deleted < original.count { clearedAll = false }
        }

        updateStatus()
        if deleted > before { return .delete(deleted - before) }
        if deleted < before {
            let start = original.count - before
            let end = original.count - deleted
            return .insert(String(original[start..<end]))
        }
        return .none
    }

    public func endSession() -> BackspaceScrubResult {
        let text = String(original.suffix(deleted))
        let words = Self.wordCount(text)
        let result = BackspaceScrubResult(
            wordsDeletedCount: words,
            deletedFullText: text,
            singleDeletedWord: words == 1 ? text.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        )
        cancelSession()
        return result
    }

    public func cancelSession() {
        isActive = false
        original = []
        deleted = 0
        clearedAll = false
        updateStatus()
    }

    // MARK: - Boundaries

    private func nextDeletedCount(from current: Int, unit: ScrubGranularity) -> Int {
        var idx = original.count - current
        guard idx > 0 else { return original.count }
        switch unit {
        case .character:
            idx -= 1
        case .word:
            while idx > 0 && original[idx - 1].isWhitespace { idx -= 1 }
            while idx > 0 && !original[idx - 1].isWhitespace { idx -= 1 }
        case .sentence:
            while idx > 0 && original[idx - 1].isWhitespace { idx -= 1 }
            if idx > 0 && ".!?".contains(original[idx - 1]) { idx -= 1 }
            while idx > 0 && !".!?\n".contains(original[idx - 1]) { idx -= 1 }
        }
        return original.count - idx
    }

    /// Rounds a restore target so whole words (plus their trailing space) come back together.
    private func snapRestoreToWord(_ target: Int) -> Int {
        var p = original.count - target
        while p < original.count && !original[p].isWhitespace { p += 1 }
        while p < original.count && original[p] == " " { p += 1 }
        return original.count - p
    }

    private func updateStatus() {
        let text = String(original.suffix(deleted))
        status = BackspaceScrubStatus(
            deletedCharacters: deleted,
            deletedWords: Self.wordCount(text),
            clearedAll: clearedAll && deleted == original.count && deleted > 0,
            granularity: granularity,
            isRestoring: movingRight
        )
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }
}
