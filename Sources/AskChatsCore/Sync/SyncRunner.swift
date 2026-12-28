import Foundation

public struct SyncSettings: Sendable, Equatable {
    /// Which files to save. Video would fill the disk.
    public var fileKinds: Set<MessageKind>
    /// Per sync, so that a first sync does not fetch years of files at once.
    public var pace: MediaPace
    public var freshness: FreshenLimits

    public init(
        fileKinds: Set<MessageKind> = [.image, .document, .voice, .audio], pace: MediaPace = .init(),
        freshness: FreshenLimits = .init()
    ) {
        self.fileKinds = fileKinds; self.pace = pace; self.freshness = freshness
    }
}

/// One whole sync of one number: open WhatsApp and wait for its latest messages, store them, fetch files, read pictures.
public struct SyncRunner: Sendable {
    let store: ArchiveStore
    let media: MediaFolder
    /// Asked at the start of each sync, so a change in Settings counts for the next one.
    let settings: @Sendable () -> SyncSettings
    let freshener: Freshener
    let recognizer: any TextRecognizing
    let makeReader: @Sendable (DetectedSource) throws -> any SourceReader

    public init(
        store: ArchiveStore, media: MediaFolder, settings: @escaping @Sendable () -> SyncSettings = { SyncSettings() },
        freshener: Freshener,
        recognizer: any TextRecognizing = VisionTextRecognizer(),
        makeReader: @escaping @Sendable (DetectedSource) throws -> any SourceReader
    ) {
        self.store = store; self.media = media; self.settings = settings; self.freshener = freshener
        self.recognizer = recognizer; self.makeReader = makeReader
    }

    public func run(
        _ source: DetectedSource, approval: BackupApproval, onStep: @escaping @Sendable (SyncStep) async -> Void = { _ in }
    ) async throws -> SyncReport {
        // Checked here as well as in the engine, because opening WhatsApp already acts on the number.
        guard source.account == approval.account else { throw SourceError.accountUnreadable }
        guard approval.isValid(at: .now) else { throw BackupError.approvalExpired }
        guard try store.mode(for: approval.account) != .never else { throw BackupError.numberIsOff(approval.account) }

        let settings = settings()
        let reader = try makeReader(source)
        let fresh = try await freshener.bringUpToDate(source, reader: reader, limits: settings.freshness) { step in
            if let step = SyncStep(step) { await onStep(step) }
        }
        let merged = try await BackupEngine(store: store).run(reader, sourceID: source.id, approval: approval) {
            await onStep(.readingMessages(done: $0.done, total: $0.total))
        }
        var report = SyncReport(
            account: approval.account, source: source.title, finishedAt: .now, messages: merged,
            newestMessageAt: fresh.newestMessageAt, isUpToDate: fresh.isUpToDate)
        report.isConfirmed = fresh.isConfirmed
        if fresh.isUpToDate { noteCaughtUp(&report) }
        await finish(&report, settings: settings, reader: reader, onStep: onStep)
        // What was stored stays, but a sync that was stopped must not read as a finished one.
        try Task.checkCancellation()
        report.finishedAt = .now
        return report
    }

    private func noteCaughtUp(_ report: inout SyncReport) {
        do {
            try store.setCaughtUp(report.account, at: .now)
        } catch {
            report.notes.append("The time of this sync could not be saved. Sync again to mark it up to date.")
        }
    }

    /// The messages are stored by now, so a failure here is noted and does not undo the sync.
    private func finish(
        _ report: inout SyncReport, settings: SyncSettings, reader: any SourceReader,
        onStep: @escaping @Sendable (SyncStep) async -> Void
    ) async {
        do {
            _ = try PhoneExportReconciler.run(store, account: report.account, media: media)
        } catch {
            report.notes.append("Imported chats could not be matched with the new messages.")
        }
        do {
            let files = try await MediaSync.fetchMissing(
                account: report.account, reader: reader, store: store, folder: media, kinds: settings.fileKinds,
                pace: settings.pace, onProgress: { await onStep(.savingFiles(done: $0, total: $1)) })
            report.filesSaved = files.saved
            report.filesMissing = files.unavailable
            report.filesWaiting = files.remaining
            if case .sourceNotReady(let reason) = files.stopped { report.notes.append(reason) }
        } catch {
            report.notes.append("Files were not saved: \(error.localizedDescription)")
        }
        guard !Task.isCancelled else { return }
        do {
            let total = try store.unreadPictureCount()
            if total > 0 { await onStep(.readingPictures(done: 0, total: total)) }
            let progress = StepRelay(onStep)
            let read = try await PictureReader(store: store, media: media, recognizer: recognizer).readNew { done in
                progress.send(.readingPictures(done: done, total: max(done, total)))
            }
            report.picturesRead = read.read
            if read.read > 0, !read.readsArabic {
                report.notes.append("This version of macOS cannot read Arabic in pictures, so Arabic receipts are missed.")
            }
        } catch {
            report.notes.append("The words in new pictures were not read.")
        }
    }
}

/// Passes steps from a synchronous callback on, in order.
private final class StepRelay: Sendable {
    private let continuation: AsyncStream<SyncStep>.Continuation

    init(_ onStep: @escaping @Sendable (SyncStep) async -> Void) {
        let (steps, continuation) = AsyncStream.makeStream(of: SyncStep.self, bufferingPolicy: .bufferingNewest(1))
        self.continuation = continuation
        Task { for await step in steps { await onStep(step) } }
    }

    func send(_ step: SyncStep) { continuation.yield(step) }
    deinit { continuation.finish() }
}

extension SyncStep {
    /// The end of waiting is not a step of its own: reading starts right after it.
    init?(_ step: FreshenStep) {
        switch step {
        case .openingWhatsApp: self = .openingWhatsApp
        case .waitingForWhatsApp: self = .waitingForWhatsApp
        case .receivingMessages: self = .receivingMessages
        case .checkingForMore: self = .checkingForMore
        case .upToDate, .gaveUp: return nil
        }
    }
}
