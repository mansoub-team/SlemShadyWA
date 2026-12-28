import Foundation

/// The merge rules for one message, with no database involved.
enum MessageMerger {
    struct Outcome {
        var merged: StoredMessage
        /// Text to add to the edit history, with the date it was replaced.
        var previousText: (text: String, replacedAt: Date)?
        var newlyDeleted = false
        /// A deletion inferred earlier in the same run turned out to be a poorer duplicate.
        var restored = false
    }

    /// Makes empty strings `nil`, so later rules only have to look for `nil`.
    static func cleaned(_ message: Message) -> Message {
        var copy = message
        // A broken number from a source would break ordering and export.
        if let sentAt = message.sentAt, !sentAt.timeIntervalSinceReferenceDate.isFinite { copy.sentAt = nil }
        if let duration = message.media?.duration, !duration.isFinite { copy.media?.duration = nil }
        copy.senderID = message.senderID.nonEmpty
        copy.senderName = message.senderName.nonEmpty
        copy.text = message.text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        copy.quotedStanzaID = message.quotedStanzaID.nonEmpty
        copy.quotedText = message.quotedText.nonEmpty
        copy.media?.mimeType = message.media?.mimeType.nonEmpty
        copy.media?.fileName = message.media?.fileName.nonEmpty
        copy.media?.archivedPath = message.media?.archivedPath.nonEmpty
        return copy
    }

    /// `seenAt` is when the incoming version was seen. An older one only fills gaps.
    /// Records with the same `seenAt` come from one backup run, so they are copies of each other.
    static func merge(existing: StoredMessage, incoming: Message, seenAt: Date) -> Outcome {
        let old = existing.message
        // A bare "deleted" record carries no content worth merging.
        if incoming.kind == .deleted {
            var merged = existing
            merged.message.isDeletedAtSource = true
            // Who deleted it, learnt later, for a message that was never seen itself.
            if old.kind == .deleted, old.text == nil { merged.message.text = incoming.text }
            merged.vanishedAt = nil
            return Outcome(merged: merged, newlyDeleted: !old.isDeletedAtSource)
        }
        let isOlder = seenAt < existing.versionAt
        let textVanished = old.kind != .system && old.kind != .unknown && old.text != nil && incoming.text == nil && seenAt > existing.confirmedAt
        let wasMistake = incoming.text != nil && existing.vanishedAt != nil
        let wasDeleted = old.isDeletedAtSource && !wasMistake

        var result = textVanished ? old : combined(old, incoming, preferIncoming: !isOlder)
        result.isDeletedAtSource = wasDeleted || incoming.isDeletedAtSource || textVanished
        var merged = existing
        var previousText: (text: String, replacedAt: Date)?
        if !isReworded(old, incoming), let before = old.text, let after = incoming.text, before != after {
            previousText = isOlder ? (after, existing.versionAt) : (before, seenAt)
            if !isOlder { result.isEdited = true }
        }
        merged.message = result
        if !isOlder, result.text != old.text || result.media != old.media { merged.versionAt = seenAt }
        if incoming.text != nil { merged.confirmedAt = max(existing.confirmedAt, seenAt) }
        if textVanished, !old.isDeletedAtSource { merged.vanishedAt = seenAt }
        if wasMistake || incoming.isDeletedAtSource { merged.vanishedAt = nil }
        return Outcome(
            merged: merged, previousText: previousText,
            newlyDeleted: result.isDeletedAtSource && !old.isDeletedAtSource,
            restored: old.isDeletedAtSource && !result.isDeletedAtSource)
    }

    /// The words of these kinds are the reader's own: a newer version of it or a changed contact name gives others,
    /// and nobody has edited anything.
    private static func isReworded(_ one: Message, _ other: Message) -> Bool {
        [one.kind, other.kind].contains { $0 == .system || $0 == .unknown }
    }

    private static func combined(_ old: Message, _ new: Message, preferIncoming: Bool) -> Message {
        func pick<T>(_ a: T?, _ b: T?) -> T? { preferIncoming ? b ?? a : a ?? b }
        var result = old
        result.senderID = pick(old.senderID, new.senderID)
        result.senderName = pick(old.senderName, new.senderName)
        result.sentAt = pick(old.sentAt, new.sentAt)
        let oldIsGood = old.kind != .system && old.kind != .unknown && old.kind != .deleted
        let newIsVague = new.kind == .unknown || new.kind == .system
        if oldIsGood, newIsVague, old.text != nil {
            result.text = old.text
        } else {
            result.text = pick(old.text, new.text)
        }
        result.quotedStanzaID = pick(old.quotedStanzaID, new.quotedStanzaID)
        result.quotedText = pick(old.quotedText, new.quotedText)
        result.media = combinedMedia(old.media, new.media, preferIncoming: preferIncoming)
        result.sourceType = pick(old.sourceType.nonEmpty, new.sourceType.nonEmpty) ?? ""
        let oldIsVague = old.kind == .unknown || old.kind == .deleted
        if new.kind != .unknown, !(oldIsGood && new.kind == .system), preferIncoming || oldIsVague { result.kind = new.kind }
        if preferIncoming {
            result.isFromMe = new.isFromMe
            result.isStarred = new.isStarred
        }
        result.isForwarded = old.isForwarded || new.isForwarded
        result.isEdited = old.isEdited || new.isEdited
        return result
    }

    private static func combinedMedia(_ old: MediaInfo?, _ new: MediaInfo?, preferIncoming: Bool) -> MediaInfo? {
        guard let old else { return new }
        guard let new else { return old }
        let (first, second) = preferIncoming ? (new, old) : (old, new)
        return MediaInfo(
            mimeType: first.mimeType ?? second.mimeType, fileName: first.fileName ?? second.fileName,
            byteCount: first.byteCount ?? second.byteCount, duration: first.duration ?? second.duration,
            archivedPath: first.archivedPath ?? second.archivedPath)
    }

    /// Keeps one message per key, merging fields so neither copy's text nor archived file is lost.
    static func deduplicated(_ messages: [(message: Message, seenAt: Date)]) -> [(message: Message, seenAt: Date)] {
        var indexByKey: [MessageKey: Int] = [:]
        var kept: [(message: Message, seenAt: Date)] = []
        for item in messages {
            let candidate = (message: cleaned(item.message), seenAt: item.seenAt)
            guard let index = indexByKey[candidate.message.key] else {
                indexByKey[candidate.message.key] = kept.count
                kept.append(candidate)
                continue
            }
            let current = kept[index]
            let preferCandidate: Bool
            if richness(candidate.message) != richness(current.message) {
                preferCandidate = richness(candidate.message) > richness(current.message)
            } else {
                preferCandidate = candidate.seenAt >= current.seenAt
            }
            var merged = combined(current.message, candidate.message, preferIncoming: preferCandidate)
            let deleted = [current.message, candidate.message].contains { $0.isDeletedAtSource || $0.kind == .deleted }
            merged.isDeletedAtSource = deleted
            kept[index] = (message: merged, seenAt: max(current.seenAt, candidate.seenAt))
        }
        return kept
    }

    /// Two archived rows that turned out to be one message: `first` is the richer and takes what only the other
    /// has. Where their words differ the newer ones win and the older ones are returned for the history.
    static func joined(
        _ first: StoredMessage, _ second: StoredMessage
    ) -> (merged: StoredMessage, replaced: (text: String, at: Date)?) {
        var merged = first
        merged.message = combined(first.message, second.message, preferIncoming: false)
        merged.message.isStarred = first.message.isStarred || second.message.isStarred
        merged.message.isDeletedAtSource = first.message.isDeletedAtSource || second.message.isDeletedAtSource
        merged.confirmedAt = max(first.confirmedAt, second.confirmedAt)
        // A deletion that either copy saw for certain is no longer only inferred.
        let isCertain = [first, second].contains { $0.message.isDeletedAtSource && $0.vanishedAt == nil }
        merged.vanishedAt = isCertain ? nil : first.vanishedAt ?? second.vanishedAt
        guard !isReworded(first.message, second.message), let one = first.message.text, let two = second.message.text,
              one != two else { return (merged, nil) }
        let (older, newer) = first.versionAt <= second.versionAt ? (first, second) : (second, first)
        merged.message.text = newer.message.text
        merged.message.isEdited = true
        merged.versionAt = newer.versionAt
        return (merged, older.message.text.map { ($0, newer.versionAt) })
    }

    static func richness(_ message: Message) -> Int {
        (message.text != nil ? 4 : 0) + (message.media?.archivedPath != nil ? 2 : 0) + (message.kind != .deleted ? 1 : 0)
    }
}
