import Foundation

/// The AppleScript path's way of running `PageScript`: the answer is left in an attribute of the page,
/// read from there in pieces, and removed.
enum WebPayload {
    /// Starts `operation` and leaves its answer in `attribute`, which removes itself if nobody collects it.
    static func wrapped(_ operation: PageOperation, attribute: String, account: AccountID) throws -> String {
        """
        void((async () => {
        const out = await (\(PageScript.source))(\(try literal(operation.name)), \
        \(try literal(operation.arguments)), \(try literal(account.rawValue)));
        const name = \(try literal(attribute));
        document.documentElement.setAttribute(name, out);
        setTimeout(() => document.documentElement.removeAttribute(name), 120000);
        })())
        """
    }

    /// Answers `''` while there is nothing yet, else `<length> <end> <text from offset to end>`. A whole
    /// file does not fit in one Apple event, and half a surrogate pair would be lost on the way. The answer
    /// leaves the page with its last piece.
    static func read(attribute: String, from offset: Int, size: Int) throws -> String {
        """
        (() => {
        const all = document.documentElement.getAttribute(\(try literal(attribute))) || '';
        if (!all) return '';
        let end = Math.min(all.length, \(offset) + \(size));
        const last = all.charCodeAt(end - 1);
        if (end < all.length && last >= 0xD800 && last < 0xDC00) end += 1;
        if (end >= all.length) document.documentElement.removeAttribute(\(try literal(attribute)));
        return all.length + ' ' + end + ' ' + all.slice(\(offset), end);
        })()
        """
    }

    static func remove(attributes: [String]) throws -> String {
        try attributes.map { "document.documentElement.removeAttribute(\(try literal($0))); " }.joined() + "''"
    }

    /// The mark of a running `files` operation. Without it the page starts no further download.
    static let downloading = "data-askc-files"

    /// A value written as JavaScript source.
    static func literal(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
