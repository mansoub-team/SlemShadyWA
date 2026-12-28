import AskChatsCore
import Foundation

/// Estimates how long the current step still takes, from how fast it went so far.
struct TimeLeft: Equatable, Sendable {
    /// Before this much has passed or been done, an estimate would jump around.
    static let minimumTime: TimeInterval = 5
    static let minimumPart = 0.02

    private var step: SyncStep?
    private var startedAt = Date.distantPast
    private var startedFrom = 0.0
    private(set) var seconds: TimeInterval?

    mutating func follow(_ new: SyncStep, at now: Date) {
        let part = new.fraction
        if part == nil || step.map({ !$0.isSameKind(as: new) }) ?? true {
            (startedAt, startedFrom, seconds) = (now, part ?? 0, nil)
        } else if let part {
            let time = now.timeIntervalSince(startedAt), gained = part - startedFrom
            seconds = time >= Self.minimumTime && gained >= Self.minimumPart ? time / gained * (1 - part) : nil
        }
        step = new
    }
}

private extension SyncStep {
    func isSameKind(as other: SyncStep) -> Bool {
        switch (self, other) {
        case (.readingMessages, .readingMessages), (.savingFiles, .savingFiles),
            (.readingPictures, .readingPictures): true
        default: self == other
        }
    }
}
