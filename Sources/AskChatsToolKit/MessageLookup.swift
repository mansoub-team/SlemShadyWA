import AskChatsCore
import Foundation

/// One archived message by its ID.
enum MessageLookup {
    static func find(_ store: ArchiveStore, _ arguments: Arguments) throws -> SearchHit {
        guard let id = try arguments.integer("message_id") else { throw ToolError.usage("message_id is needed.") }
        guard let hit = try store.message(rowID: id) else {
            throw ToolError.notFound("No message has this ID. Use the id of a message in another answer.")
        }
        return hit
    }

    /// Only the media folder is read: the path is checked part by part and links are refused.
    static func file(_ hit: SearchHit, _ context: ToolContext) -> URL? {
        hit.message.message.media?.archivedPath.flatMap { MediaFolder(root: context.folders.media).url(for: $0) }
    }
}
