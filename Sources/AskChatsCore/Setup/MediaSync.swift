import Foundation

public struct MediaSyncResult: Sendable, Equatable {
    public enum Stop: Sendable, Equatable {
        case cancelled
        /// A long run of files that WhatsApp no longer has. Older ones have most likely gone as well.
        case expired
        /// WhatsApp stopped answering; the text says what to do.
        case sourceNotReady(String)
    }

    public var saved: Int
    /// Tried, not saved, and noted in the archive.
    public var unavailable: Int
    /// Still missing and not tried this time.
    public var remaining: Int
    /// `nil` when everything this sync may ask for was tried.
    public var stopped: Stop?

    public init(saved: Int = 0, unavailable: Int = 0, remaining: Int = 0, stopped: Stop? = nil) {
        self.saved = saved; self.unavailable = unavailable; self.remaining = remaining; self.stopped = stopped
    }
}

/// How many files one sync asks WhatsApp for, and how fast. Files are the only part of a sync that uses the
/// network, so this stays near what a person does who scrolls through chats; the rest follows in later syncs.
public struct MediaPace: Sendable, Equatable {
    public var files: Int
    public var bytes: Int64
    /// Between two rounds.
    public var pause: Duration

    public init(files: Int = 600, bytes: Int64 = 500 * 1024 * 1024, pause: Duration = .seconds(1)) {
        self.files = files; self.bytes = bytes; self.pause = pause
    }
}

/// Copies the files of archived messages, newest first and a few at a time, so WhatsApp is not hurried.
public enum MediaSync {
    /// This many unexplained failures in a row mean the fault is not in the files.
    static let failureLimit = 5
    static let expiredLimit = 30
    /// One round asks for this many files, or fewer when they are large.
    static let roundCount = 12
    static let roundBytes: Int64 = 6 * 1024 * 1024
    /// Taken for a file whose size WhatsApp did not give.
    private static let guessedBytes: Int64 = 1024 * 1024
    private static let notAnswering = "WhatsApp stopped answering. Open it and sync again."

    public static func fetchMissing(
        account: AccountID, reader: any SourceReader, store: ArchiveStore, folder: MediaFolder,
        kinds: Set<MessageKind>, pace: MediaPace = MediaPace(),
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onProgress: @Sendable (_ done: Int, _ total: Int) async -> Void = { _, _ in }
    ) async throws -> MediaSyncResult {
        guard try store.mode(for: account) != .never else { throw BackupError.numberIsOff(account) }
        let wanted = try store.mediaWanted(account: account, kinds: kinds, limit: .max)
        let batch = Self.batch(wanted, pace: pace, for: reader)
        var result = MediaSyncResult(remaining: wanted.count)
        guard !batch.isEmpty else { return result }
        let live = try await reader.currentAccount()
        guard live == account else { throw SourceError.accountChanged(expected: account, found: live) }

        var failuresInARow = 0, goneInARow = 0, done = 0
        // What WhatsApp was asked for, including requests whose answer never came: those cost it just as much.
        var asked = 0, askedBytes: Int64 = 0
        // After a round that failed as a whole, its files are asked for alone, so that one cannot spoil the rest.
        var aloneUntil = 0
        await onProgress(0, batch.count)
        while done < batch.count {
            let tooLarge = isTooLarge(batch[done], for: reader)
            let alone = done < aloneUntil || tooLarge
            let round = alone ? [batch[done]] : Self.round(batch[done...].prefix { !isTooLarge($0, for: reader) })
            // Repeated requests can use up what this sync may ask for. The rest follows in the next one.
            if !tooLarge, asked > 0,
               asked + round.count > pace.files || askedBytes + bytes(of: round) > pace.bytes { return result }
            let outcomes: [FileOutcome]
            do {
                if asked > 0, !tooLarge { try await sleep(pace.pause) }
                try Task.checkCancellation()
                // The user can switch a number off while a long copy runs.
                guard try store.mode(for: account) != .never else { throw BackupError.numberIsOff(account) }
                // Known to be too large: noted without a trip to WhatsApp.
                outcomes = tooLarge ? [.tooLarge] : try await reader.files(for: round)
            } catch is CancellationError {
                result.stopped = .cancelled
                return result
            } catch let error as BackupError {
                throw error
            } catch let error as SourceError where error.concernsTheSource {
                result.stopped = .sourceNotReady(error.errorDescription ?? notAnswering)
                return result
            } catch where round.count > 1 {
                asked += round.count
                askedBytes += bytes(of: round)
                aloneUntil = done + round.count
                continue
            } catch {
                outcomes = [.failed("")]
            }
            if !tooLarge {
                let tried = zip(round, outcomes).filter { $1 != .notTried }.map(\.0)
                asked += tried.count
                askedBytes += bytes(of: tried)
            }
            // A round without a single answer would be asked for again for ever.
            guard let first = outcomes.first, first != .notTried else {
                result.stopped = .sourceNotReady(notAnswering)
                return result
            }
            for (request, outcome) in zip(round, outcomes) {
                let reason: String
                switch outcome {
                case .notTried: continue
                case .file(let file):
                    let path = try folder.save(file.data, account: account, fileExtension: file.fileExtension)
                    try store.mediaSaved(request.id, path: path)
                    result.saved += 1
                    reason = ""
                case .unavailable: reason = "not available"
                case .tooLarge: reason = "too large"
                case .failed: reason = "could not be read"
                }
                if case .failed = outcome {
                    failuresInARow += 1
                    guard failuresInARow < failureLimit, await isReady(reader) else {
                        result.stopped = .sourceNotReady(notAnswering)
                        return result
                    }
                } else {
                    failuresInARow = 0
                }
                if !reason.isEmpty {
                    try store.mediaFailed(request.id, reason: reason)
                    result.unavailable += 1
                }
                result.remaining -= 1
                switch outcome {
                case .unavailable: goneInARow += 1
                case .file: goneInARow = 0
                default: break
                }
            }
            // Files are started in order, so those there was no time for are the last ones.
            done += outcomes.prefix(round.count).filter { $0 != .notTried }.count
            await onProgress(done, batch.count)
            if goneInARow >= expiredLimit, done < batch.count {
                result.stopped = .expired
                return result
            }
        }
        return result
    }

    /// The newest files, as many as this sync may ask for. Those known to be too large cost WhatsApp nothing.
    static func batch(_ wanted: [MediaRequest], pace: MediaPace, for reader: any SourceReader) -> [MediaRequest] {
        var files = 0, bytes: Int64 = 0
        return Array(wanted.prefix { request in
            if isTooLarge(request, for: reader) { return files < pace.files }
            files += 1
            bytes += size(of: request)
            return files <= pace.files && (files == 1 || bytes <= pace.bytes)
        })
    }

    private static func size(of request: MediaRequest) -> Int64 { max(request.media.byteCount ?? guessedBytes, 0) }
    private static func bytes(of requests: [MediaRequest]) -> Int64 { requests.reduce(0) { $0 + size(of: $1) } }

    /// The next files, as many as fit in one round. Always at least one.
    static func round(_ waiting: ArraySlice<MediaRequest>) -> [MediaRequest] {
        var bytes: Int64 = 0
        return Array(waiting.prefix(roundCount).enumerated().prefix { index, request in
            bytes += size(of: request)
            return index == 0 || bytes <= roundBytes
        }.map(\.element))
    }

    private static func isTooLarge(_ request: MediaRequest, for reader: any SourceReader) -> Bool {
        (request.media.byteCount ?? 0) > Int64(reader.largestFile)
    }

    private static func isReady(_ reader: any SourceReader) async -> Bool {
        (try? await reader.syncState())?.isConnected == true
    }
}
