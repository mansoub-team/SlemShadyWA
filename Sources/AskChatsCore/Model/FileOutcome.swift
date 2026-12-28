/// What became of one file that was asked for.
public enum FileOutcome: Sendable, Equatable {
    case file(MediaFile)
    /// WhatsApp no longer has it.
    case unavailable
    case tooLarge
    /// The reason holds no message text and no numbers.
    case failed(String)
    /// There was no time for it in this round. Not the file's fault.
    case notTried

    /// For a caller that wants this one file or the reason it is not there.
    func get() throws -> MediaFile {
        switch self {
        case .file(let file): return file
        case .unavailable: throw SourceError.fileUnavailable
        case .tooLarge: throw MediaTooLarge()
        case .failed(let reason): throw SourceError.unexpectedData(reason)
        case .notTried: throw SourceError.scriptFailed("WhatsApp did not answer in time")
        }
    }
}

extension SourceReader {
    /// One after another, for sources that hand over one file at a time. Returns early with what it has when the
    /// source stops being ready, so that files already read are not lost; the next call then throws.
    public func files(for requests: [MediaRequest]) async throws -> [FileOutcome] {
        var outcomes: [FileOutcome] = []
        for request in requests {
            do {
                outcomes.append(.file(try await file(for: request)))
            } catch SourceError.fileUnavailable {
                outcomes.append(.unavailable)
            } catch is MediaTooLarge {
                outcomes.append(.tooLarge)
            } catch {
                if error is CancellationError || (error as? SourceError)?.concernsTheSource == true {
                    if outcomes.isEmpty { throw error }
                    return outcomes
                }
                outcomes.append(.failed(Redaction.scrub(error.localizedDescription)))
            }
        }
        return outcomes
    }
}

extension SourceError {
    /// The app, the tab or the number is the problem, not the file or message that was asked for.
    var concernsTheSource: Bool {
        switch self {
        case .notReady, .accountUnreadable, .accountChanged: true
        case .scriptFailed, .unexpectedData, .fileUnavailable: false
        }
    }
}
