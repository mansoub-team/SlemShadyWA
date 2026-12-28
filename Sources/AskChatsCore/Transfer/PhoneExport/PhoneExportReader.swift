import Foundation

/// How much one export may hold, so a hostile file cannot fill the disk or memory.
public struct ExportLimits: Sendable, Equatable {
    public var files: Int
    public var bytes: Int
    public var textBytes: Int

    public init(files: Int = 60_000, bytes: Int = 8 << 30, textBytes: Int = 200 << 20) {
        self.files = files; self.bytes = bytes; self.textBytes = textBytes
    }
}

/// An opened export: its text, and the files that came with it.
public struct PhoneExport: Sendable {
    public let url: URL
    /// The chat's name as the export's file name gives it, if it does.
    public let fileChatName: String?
    public let text: String
    private let files: [String: File]
    private let zip: ExportZip?

    private enum File: Sendable {
        case zipped(ExportZip.Entry)
        case plain(URL, size: Int)
    }

    /// Names of the files beside the chat text, without invisible marks.
    public var fileNames: Set<String> { Set(files.keys) }

    static func key(_ name: String) -> String {
        ExportText.trimmed(ExportText.withoutMarks(name)).precomposedStringWithCanonicalMapping
    }

    public func fileSize(of name: String) -> Int? {
        switch files[Self.key(name)] {
        case .zipped(let entry): entry.size
        case .plain(_, let size): size
        case nil: nil
        }
    }

    /// Files up to this size are inflated directly in memory to avoid per-file temp folders.
    private static let inMemoryLimit = 64 << 20

    /// `nil` when the export does not hold the file. Large zipped files are unpacked via a private
    /// temporary folder; normal files are inflated directly in memory.
    public func data(of name: String) throws -> Data? {
        switch files[Self.key(name)] {
        case nil: return nil
        case .plain(let file, _):
            guard SafePaths.itemType(file) == .typeRegular else { throw PhoneExportError.unsafeArchive }
            return try Data(contentsOf: file, options: .mappedIfSafe)
        case .zipped(let entry):
            guard let zip else { return nil }
            if entry.size <= Self.inMemoryLimit { return try zip.readData(entry) }
            return try Self.unpacked(entry, of: zip)
        }
    }

    /// The bytes stay readable after the folder is gone, because they are mapped first.
    private static func unpacked(_ entry: ExportZip.Entry, of zip: ExportZip) throws -> Data {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("askchats-export-\(UUID().uuidString)")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        let file = folder.appendingPathComponent("file")
        try zip.extract(entry, to: file)
        return try Data(contentsOf: file, options: .alwaysMapped)
    }

    /// Opens a `.zip`, a folder or a `.txt`.
    public static func open(_ url: URL, limits: ExportLimits = ExportLimits()) throws -> PhoneExport {
        let source = url.resolvingSymlinksInPath()
        switch SafePaths.itemType(source) {
        case .typeDirectory?:
            return try make(url, source: source, files: try folder(source, limits: limits), zip: nil, limits: limits)
        case .typeRegular? where source.pathExtension.lowercased() == "zip":
            let zip = try ExportZip(url: source, limits: limits)
            var files: [String: File] = [:]
            for entry in zip.entries where !isClutter(entry.path) {
                let name = key(String(entry.path.split(separator: "/").last ?? ""))
                if files[name] == nil { files[name] = .zipped(entry) }
            }
            return try make(url, source: source, files: files, zip: zip, limits: limits)
        case .typeRegular? where source.pathExtension.lowercased() == "txt":
            let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= limits.textBytes else { throw PhoneExportError.tooLarge }
            let text = decode(try Data(contentsOf: source))
            var name = chatName(fromFileName: source.deletingPathExtension().lastPathComponent)
            if name == nil, source.lastPathComponent == "_chat.txt" {
                name = chatName(fromFileName: source.deletingLastPathComponent().lastPathComponent)
            }
            return PhoneExport(url: url, fileChatName: name, text: text, files: [:], zip: nil)
        default:
            throw PhoneExportError.notAnExport
        }
    }

    private static func isClutter(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts.contains("__MACOSX") || parts.last?.hasPrefix(".") != false
    }

    private static func folder(_ root: URL, limits: ExportLimits) throws -> [String: File] {
        var files: [String: File] = [:]
        var count = 0, total = 0
        var pending = [root]
        while let next = pending.popLast() {
            for name in try FileManager.default.contentsOfDirectory(atPath: next.path).sorted()
                where !isClutter(name) {
                let item = next.appendingPathComponent(name)
                switch SafePaths.itemType(item) {
                case .typeDirectory?: pending.append(item)
                case .typeRegular?:
                    let size = try item.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    total += size
                    count += 1
                    guard total <= limits.bytes else { throw PhoneExportError.tooLarge }
                    if files[key(name)] == nil { files[key(name)] = .plain(item, size: size) }
                default: throw PhoneExportError.unsafeArchive
                }
                guard count + pending.count <= limits.files else { throw PhoneExportError.tooLarge }
            }
        }
        return files
    }

    /// Picks the chat among the text files: a document in the chat can be a `.txt` too.
    private static func make(
        _ url: URL, source: URL, files: [String: File], zip: ExportZip?, limits: ExportLimits
    ) throws -> PhoneExport {
        let export = PhoneExport(url: url, fileChatName: nil, text: "", files: files, zip: zip)
        let texts = files.keys.filter { $0.lowercased().hasSuffix(".txt") }.sorted()
        let named = texts.filter { chatName(fromFileName: ($0 as NSString).deletingPathExtension) != nil }
        let preferred = texts.filter { $0 == "_chat.txt" } + named
        let found = try chat(among: preferred.isEmpty ? texts : [preferred[0]], in: export, limits: limits)
        guard let found else { throw PhoneExportError.notAnExport }
        let own = source.pathExtension.lowercased() == "zip" ? source.deletingPathExtension() : source
        let title = chatName(fromFileName: own.lastPathComponent)
            ?? chatName(fromFileName: (found.name as NSString).deletingPathExtension)
        var rest = files
        rest[found.name] = nil
        return PhoneExport(url: url, fileChatName: title, text: found.text, files: rest, zip: zip)
    }

    private struct ChatText {
        var name: String
        var text: String
        var lines: Int
    }

    /// The text file with the most message lines.
    private static func chat(among names: [String], in export: PhoneExport, limits: ExportLimits) throws -> ChatText? {
        var best: ChatText?
        for name in names {
            let size: Int = export.fileSize(of: name) ?? 0
            guard size <= limits.textBytes else { throw PhoneExportError.tooLarge }
            guard let data = try export.data(of: name) else { continue }
            let text: String = decode(data)
            var lines = 0
            for line in text.unicodeScalars.split(separator: "\n") where ExportHeader(Substring(line)) != nil {
                lines += 1
            }
            if lines > (best?.lines ?? -1) { best = ChatText(name: name, text: text, lines: lines) }
        }
        return best
    }

    private static func decode(_ data: Data) -> String {
        let utf16: [[UInt8]] = [[0xFF, 0xFE], [0xFE, 0xFF]]
        if utf16.contains(Array(data.prefix(2))), let text = String(data: data, encoding: .utf16) { return text }
        return String(decoding: data, as: UTF8.self)
    }

    /// `WhatsApp Chat with Ahmed (1)` and the Arabic and other forms give `Ahmed`.
    static func chatName(fromFileName fileName: String) -> String? {
        let name = key(fileName)
        for prefix in ExportPhrases.fileNamePrefixes {
            guard let range = name.range(of: prefix, options: [.anchored, .caseInsensitive]) else { continue }
            // Downloading the same export twice adds a counter.
            let rest = String(name[range.upperBound...]).replacing(/\s\([0-9]{1,2}\)$/, with: "")
            return ExportText.trimmed(rest).nonEmpty
        }
        return nil
    }
}
