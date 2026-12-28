import AskChatsCore
import Testing
@testable import AskChatsToolKit

@Suite struct EventAnswerTests {
    @Test func aPollComesWithItsResult() async throws {
        let home = try ToolHome()
        let store = try home.store()
        let poll = toolMessage("p", toolMona, "When?\n• Friday\n• Sunday", daysAgo: 1, kind: .poll)
        func put(_ sender: String, _ name: String?, _ emoji: String, isVote: Bool = true) -> Reaction {
            Reaction(message: poll.key, senderID: sender, senderName: name, emoji: emoji, isVote: isVote)
        }
        _ = try store.merge(PullBatch(messages: [poll], reactions: [
            put("a", "Omar", "☑ Sunday"), put("b", nil, "☑ Friday"), put("c", "Nada", "☑ Friday"),
            put("a", "Omar", "👍", isVote: false),
        ]), into: toolNumberA, at: toolNow)
        let reply = try await toolCall(home, "read_chat", ["chat_id": .string(toolMona)])
        let message = try #require(reply.data["messages"]?.list?.first)
        let votes = try #require(message["untrusted_votes"]?.text?.split(separator: "\n"))
        #expect(votes.count == 2 && votes[0].hasPrefix("☑ Friday: 2 (") && votes[1] == "☑ Sunday: 1 (Omar)")
        #expect(message["untrusted_reactions"]?.text == "👍 Omar")
    }
}
