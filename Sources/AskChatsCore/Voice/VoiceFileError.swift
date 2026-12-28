import Foundation

/// Why a voice or audio file cannot be played. Never carries anything from inside the file.
public enum VoiceFileError: Error, Equatable, LocalizedError {
    case missing
    case tooLarge
    case notOpus
    case unsupported
    case damaged

    public var errorDescription: String? {
        switch self {
        case .missing: "The file is not in the archive folder any more. Sync the number again to save it."
        case .tooLarge: "This file is too large to play here. Open it from the archive folder instead."
        case .notOpus, .damaged: "This sound file is damaged or in a format this Mac cannot play."
        case .unsupported: "This sound file uses a layout this app cannot play. Open it from the archive folder instead."
        }
    }
}
