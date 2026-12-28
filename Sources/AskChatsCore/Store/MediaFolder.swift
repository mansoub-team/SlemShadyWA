import CryptoKit
import Foundation

/// Files belonging to messages, stored once per content under `<number>/<content hash>.<ending>`.
public struct MediaFolder: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    /// Returns the path to keep with the message.
    public func save(_ data: Data, account: AccountID, fileExtension: String?) throws -> String {
        let digest = SHA256.hash(data: data)
        var hex = [UInt8]()
        hex.reserveCapacity(64)
        for byte in digest {
            hex.append(Self.hexDigits[Int(byte >> 4)])
            hex.append(Self.hexDigits[Int(byte & 0x0F)])
        }
        let hash = String(decoding: hex, as: UTF8.self)
        let ending = Self.safeEnding(fileExtension).map { "." + $0 } ?? ""
        let path = "\(account.rawValue)/\(hash)\(ending)"
        guard try SafePaths.regularFile(path, under: root) == nil else { return path }
        let destination = try SafePaths.destination(path, under: root)
        try data.write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        return path
    }

    /// `nil` when the file is not there or the path is not one this folder would have made.
    public func url(for path: String) -> URL? { (try? SafePaths.regularFile(path, under: root)) ?? nil }

    func delete(_ path: String) throws {
        guard let file = try SafePaths.regularFile(path, under: root) else { return }
        try FileManager.default.removeItem(at: file)
    }

    private static func safeEnding(_ text: String?) -> String? {
        guard let text = text?.lowercased(), (1...8).contains(text.count),
              text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return text
    }
}
