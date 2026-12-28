import Foundation

/// What two copies of one message from different sources still agree on.
struct ExportProbe {
    var time: Double
    /// Android exports only say the minute.
    var isToTheMinute: Bool
    var isFromMe: Bool
    var kind: MessageKind
    /// The words of a text message, or a file's caption.
    var text: String
    /// Set when the export only says that some file was left out.
    var isAnyMedia = false
    var isDeleted = false
    var byteCount: Int64?
    var documentName: String?
    /// The content hash of a file that is in the archive.
    var fileHash: String?
    /// Deleted here by the user, so there may be nothing left to compare.
    var isRemoved = false
}

/// The matching rules shared by the importer and the reconciler.
enum ExportMatcher {
    enum Family: Hashable {
        case text, image, video, sound, document, sticker, contact, location, poll, call, system, other
        /// A file of a kind the export did not say.
        case anyMedia

        static let files: [Family] = [.image, .video, .sound, .document, .sticker]

        init(_ kind: MessageKind) {
            switch kind {
            case .text, .link: self = .text
            case .image: self = .image
            case .video, .gif: self = .video
            case .voice, .audio: self = .sound
            case .document: self = .document
            case .sticker: self = .sticker
            case .contact: self = .contact
            case .location: self = .location
            case .poll: self = .poll
            case .call: self = .call
            case .system: self = .system
            case .deleted, .unknown: self = .other
            }
        }
    }

    private struct Bucket: Hashable {
        var isFromMe: Bool
        /// `nil` holds every family, for deletion notices.
        var family: Family?
    }

    /// Pairs each probe with at most one candidate and each candidate with at most one probe.
    /// - Returns: For each index of `probes` that found one, the index in `candidates`.
    static func pair(_ probes: [ExportProbe], with candidates: [ExportProbe]) -> [Int: Int] {
        var buckets: [Bucket: [Int]] = [:]
        for (index, candidate) in candidates.enumerated() {
            let family = candidate.isAnyMedia ? Family.anyMedia : Family(candidate.kind)
            buckets[Bucket(isFromMe: candidate.isFromMe, family: family), default: []].append(index)
            if candidate.isDeleted { buckets[Bucket(isFromMe: candidate.isFromMe, family: nil), default: []].append(index) }
        }
        for key in buckets.keys {
            buckets[key]?.sort { (candidates[$0].time, $0) < (candidates[$1].time, $1) }
        }
        let order = probes.indices.sorted { (probes[$0].time, $0) < (probes[$1].time, $1) }
        var used = [Bool](repeating: false, count: candidates.count)
        var pairs: [Int: Int] = [:]

        /// Unused candidates that could be this message, oldest first.
        func open(_ probe: ExportProbe, limit: Int) -> [Int] {
            let own = Family(probe.kind)
            let families: [Family?] = probe.isDeleted ? [nil]
                : probe.isAnyMedia ? Family.files + [.anyMedia]
                : Family.files.contains(own) ? [own, .anyMedia] : [own]
            var found: [Int] = []
            // The widest window of any two precisions.
            let low = probe.time - 61, high = probe.time + 61
            for family in families {
                guard let list = buckets[Bucket(isFromMe: probe.isFromMe, family: family)] else { continue }
                var start = 0, end = list.count
                while start < end {
                    let middle = (start + end) / 2
                    if candidates[list[middle]].time < low { start = middle + 1 } else { end = middle }
                }
                var taken = 0
                while start < list.count, candidates[list[start]].time <= high, taken < limit {
                    let index = list[start]
                    if !used[index], sameTime(probe, candidates[index]), sameContent(probe, candidates[index]) {
                        found.append(index)
                        taken += 1
                    }
                    start += 1
                }
            }
            return found
        }

        // Files whose size or name agree go first, so that an album is not paired by position alone.
        for index in order where probes[index].byteCount != nil || probes[index].documentName != nil {
            guard let match = open(probes[index], limit: .max).first(where: { isCertain(probes[index], candidates[$0]) })
            else { continue }
            used[match] = true
            pairs[index] = match
        }
        for index in order where pairs[index] == nil {
            let probe = probes[index]
            let found = open(probe, limit: 2)
            guard let match = found.first(where: { !differs(probe, candidates[$0]) })
                    ?? (found.count == 1 ? found.first : nil) else { continue }
            used[match] = true
            pairs[index] = match
        }
        return pairs
    }

    private static func sameTime(_ a: ExportProbe, _ b: ExportProbe) -> Bool {
        if a.isToTheMinute && b.isToTheMinute { return abs(a.time - b.time) < 1 }
        if a.isToTheMinute { return (-1..<60).contains(b.time - a.time) }
        if b.isToTheMinute { return (-1..<60).contains(a.time - b.time) }
        return abs(a.time - b.time) <= 2
    }

    private static func sameContent(_ probe: ExportProbe, _ candidate: ExportProbe) -> Bool {
        if candidate.isRemoved, candidate.text.isEmpty { return true }
        // Two different files in the archive are never one message.
        if let a = probe.fileHash, let b = candidate.fileHash, a != b { return false }
        if probe.isDeleted { return candidate.isDeleted }
        if probe.isAnyMedia || candidate.isAnyMedia {
            return probe.text.isEmpty || probe.text == candidate.text
        }
        switch Family(probe.kind) {
        case .text, .poll: return probe.text == candidate.text
        // A caption the export has must not be lost by pairing it with a copy that has another.
        case .image, .video, .sound, .document, .sticker: return probe.text.isEmpty || probe.text == candidate.text
        // Each source words these its own way.
        case .contact, .location, .call, .system, .other, .anyMedia: return true
        }
    }

    private static func isCertain(_ a: ExportProbe, _ b: ExportProbe) -> Bool {
        if let x = a.byteCount, let y = b.byteCount { return x == y }
        if let x = a.documentName, let y = b.documentName { return x == y }
        return false
    }

    private static func differs(_ a: ExportProbe, _ b: ExportProbe) -> Bool {
        if let x = a.byteCount, let y = b.byteCount, x != y { return true }
        if let x = a.documentName, let y = b.documentName, x != y { return true }
        return false
    }
}
