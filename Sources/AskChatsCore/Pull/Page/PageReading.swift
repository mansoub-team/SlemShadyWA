import Foundation
import UniformTypeIdentifiers

/// The two questions asked of a page outside a pull, turned into the reader's types.
extension WhatsAppPage {
    func syncState() async throws -> SyncState {
        let reply = try await call(.state)
        return SyncState(
            isConnected: reply.bool("connected"), isSyncing: reply.bool("syncing"),
            newestMessageAt: reply.number("newest").map { Date(timeIntervalSince1970: $0) },
            isConfirmed: reply.bool("known"))
    }

    /// One outcome for each request, in the same order.
    func files(for requests: [MediaRequest]) async throws -> [FileOutcome] {
        let ids = requests.map { "\($0.isFromMe)_\($0.key.chatID)_\($0.key.stanzaID)" }
        let rows = try await call(.files(messageIDs: ids)).objects("rows")
        guard rows.count == requests.count else { throw SourceError.unexpectedData("some files were not answered for") }
        return zip(requests, rows).map(Self.outcome)
    }

    private static func outcome(_ request: MediaRequest, _ row: JSONObject) -> FileOutcome {
        switch row.string("error") {
        case nil: break
        case "unavailable": return .unavailable
        case "large": return .tooLarge
        case "later": return .notTried
        default: return .failed("the page reported \(Redaction.scrub(row.string("detail") ?? "unknown"))")
        }
        guard let data = row.string("data").flatMap({ Data(base64Encoded: $0) }) else {
            return .failed("a file did not arrive whole")
        }
        return .file(MediaFile(data: data, fileExtension: FileEnding.of(
            name: request.media.fileName, mimeType: row.string("mimetype") ?? request.media.mimeType)))
    }
}

enum FileEnding {
    /// What WhatsApp sends most, where the system would choose an unusual ending or none.
    private static let usual = [
        "audio/ogg": "ogg", "audio/mp4": "m4a", "audio/mpeg": "mp3", "image/jpeg": "jpg", "image/webp": "webp",
        "video/mp4": "mp4",
    ]

    /// A document keeps the ending of its name; other files are named after their type.
    static func of(name: String?, mimeType: String?) -> String? {
        if let ending = name.map({ ($0 as NSString).pathExtension }), !ending.isEmpty { return ending.lowercased() }
        guard let type = mimeType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() else {
            return nil
        }
        return usual[type] ?? UTType(mimeType: type)?.preferredFilenameExtension
    }
}
