import Foundation

/// Checks and prepares the file of a voice or audio message before it reaches the player.
public enum VoiceFile {
    /// Larger files are not played in the app: reading one would fill the memory of a small Mac.
    public static let maxBytes: Int64 = 100 * 1024 * 1024

    /// Throws unless the path is a plain file within the size limit.
    public static func check(_ url: URL) throws {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true else { throw VoiceFileError.missing }
        guard let size = values.fileSize, Int64(size) <= maxBytes else { throw VoiceFileError.tooLarge }
    }

    /// The same sound as a CAF file held in memory, for Macs whose player does not read Ogg Opus.
    /// Throws `notOpus` for any other kind of file, so the caller can show its own message.
    public static func playableCopy(ofOggOpusAt url: URL) throws -> Data {
        try check(url)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw VoiceFileError.missing }
        return try OggOpusCAF.convert(data)
    }
}
