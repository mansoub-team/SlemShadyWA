import JavaScriptCore
import Testing
@testable import AskChatsCore

private let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"]
    .first { FileManager.default.isExecutableFile(atPath: $0) }

private func programs() throws -> [String] {
    let account = try #require(AccountID(rawValue: "201000000001"))
    let operations: [PageOperation] = [
        .preflight, .reactions, .votes, .state,
        .messageIDs(after: nil, count: 10), .messageIDs(after: "k\"'\u{2028}", count: 10),
        .records(.contact, after: nil, count: 10), .records(.chat, after: "a", count: 10),
        .records(.groupMetadata, after: nil, count: 10),
        .messages(ids: ["false_201000000002@c.us_A"]), .files(messageIDs: ["false_201000000002@c.us_A\"</script>", "b"]),
    ]
    return try operations.map { try WebPayload.wrapped($0, attribute: "data-askc-1", account: account) }
        + [PageScript.numberProbe, try WebPayload.read(attribute: "data-askc-1", from: 0, size: 10),
           try WebPayload.remove(attributes: ["data-askc-1", WebPayload.downloading])]
}

@Suite struct PayloadSyntaxTests {
    @Test(.enabled(if: node != nil)) func everyProgramPassesNodeCheck() throws {
        let folder = try TempFolder()
        for (index, program) in try programs().enumerated() {
            let file = try folder.file("\(index).js", Data(program.utf8))
            let process = Process()
            process.executableURL = URL(fileURLWithPath: try #require(node))
            process.arguments = ["--check", file.path]
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0, "program \(index)")
        }
    }

    @Test func everyProgramParsesInJavaScriptCore() throws {
        let context = try #require(JSContext())
        for program in try programs() {
            context.exception = nil
            context.setObject(program, forKeyedSubscript: "program" as NSString)
            context.evaluateScript("new Function(program)")
            #expect(context.exception == nil)
        }
    }
}
