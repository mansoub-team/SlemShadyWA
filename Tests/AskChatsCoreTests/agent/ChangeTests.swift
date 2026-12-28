import Foundation
import Testing
@testable import AskChatsCore

/// What was edited or deleted after it had been seen.
@Suite struct ChangeTests {
    private func deleted(_ stanza: String) -> Message {
        var made = message(stanza, text: nil, at: day(1), kind: .deleted)
        made.isDeletedAtSource = true
        return made
    }

    @Test func editsAndDeletionsOfSeenMessagesAreNews() throws {
        let store = try memoryStore()
        _ = try store.merge(batch(message("1", text: "before", at: day(1)), message("2", text: "kept", at: day(1))), into: accountA, at: day(2))
        let seen = try NewMessages.since(store)
        #expect(seen.changed.isEmpty)
        _ = try store.merge(batch(message("1", text: "after", at: day(1), edited: true), deleted("2")), into: accountA, at: day(3))
        let next = try NewMessages.since(store, seen.cursor)
        #expect(next.chats.isEmpty)
        let changed = next.changed.flatMap(\.messages)
        #expect(Set(changed.map(\.text)) == ["after", "kept"])
        #expect(changed.first { $0.text == "after" }?.earlierText == "before")
        #expect(changed.first { $0.text == "kept" }?.isDeleted == true)
        #expect(try NewMessages.since(store, next.cursor).changed.isEmpty)
    }

    @Test func aMessageNewSinceTheCursorIsOnlyAmongTheNew() throws {
        let store = try memoryStore()
        _ = try store.merge(batch(message("1", text: "old", at: day(1))), into: accountA, at: day(2))
        let seen = try NewMessages.since(store)
        _ = try store.merge(batch(message("2", text: "first words", at: day(2))), into: accountA, at: day(3))
        _ = try store.merge(batch(message("2", text: "second words", at: day(2), edited: true)), into: accountA, at: day(4))
        let next = try NewMessages.since(store, seen.cursor)
        #expect(next.chats.flatMap(\.messages).map(\.text) == ["second words"])
        #expect(next.changed.isEmpty)
    }

    @Test func mergingTheSameAgainChangesNothing() throws {
        let store = try memoryStore()
        let same = batch(message("1", text: "words", at: day(1)), deleted("2"))
        _ = try store.merge(same, into: accountA, at: day(2))
        let seen = try NewMessages.since(store)
        _ = try store.merge(same, into: accountA, at: day(3))
        #expect(try NewMessages.since(store, seen.cursor).changed.isEmpty)
    }

    @Test func changesComeInPagesWithoutAGapOrARepeat() throws {
        let store = try memoryStore()
        let names = (1...7).map(String.init)
        _ = try store.merge(PullBatch(messages: names.map { message($0, text: "before \($0)", at: day(1)) }), into: accountA, at: day(2))
        var cursor = try NewMessages.since(store).cursor
        _ = try store.merge(
            PullBatch(messages: names.map { message($0, text: "after \($0)", at: day(1), edited: true) }), into: accountA, at: day(3))
        var texts: [String] = []
        var more = true
        while more, texts.count < 20 {
            let page = try NewMessages.since(store, cursor, limit: 3)
            texts += page.changed.flatMap(\.messages).compactMap(\.text)
            (cursor, more) = (page.cursor, page.hasMore)
        }
        #expect(texts.sorted() == names.map { "after \($0)" })
    }

    @Test func theFirstLookSaysHowManyItLeavesOut() throws {
        let store = try memoryStore()
        _ = try store.merge(PullBatch(messages: (1...9).map { message("\($0)", text: "\($0)", at: day(Double($0))) }), into: accountA, at: day(10))
        let first = try NewMessages.since(store, limit: 4)
        #expect(first.chats.flatMap(\.messages).map(\.text) == ["6", "7", "8", "9"])
        #expect(first.earlier == 5)
        #expect(try NewMessages.since(store, limit: 100).earlier == 0)
    }

    @Test func aDateGivesEverythingSinceThenInPages() throws {
        let store = try memoryStore()
        _ = try store.merge(PullBatch(messages: (1...9).map { message("\($0)", text: "\($0)", at: day(Double($0))) }), into: accountA, at: day(10))
        let first = try NewMessages.since(store, from: day(4), limit: 4)
        #expect(first.hasMore)
        let second = try NewMessages.since(store, first.cursor, from: day(4), limit: 4)
        #expect(!second.hasMore)
        #expect((first.chats + second.chats).flatMap(\.messages).compactMap(\.text).sorted() == ["4", "5", "6", "7", "8", "9"])
    }

    @Test func aCursorMadeBeforeChangesWereKeptStillWorks() throws {
        let store = try memoryStore()
        _ = try store.merge(batch(message("1", text: "one", at: day(1))), into: accountA, at: day(2))
        _ = try store.merge(batch(message("1", text: "one, edited", at: day(1), edited: true)), into: accountA, at: day(3))
        let page = try NewMessages.since(store, "m1:0")
        #expect(page.chats.flatMap(\.messages).map(\.text) == ["one, edited"])
        #expect(page.changed.isEmpty)
        for bad in ["m1:1:x", "m1:1:2:3", "m1:1:-1", "m1:1:"] {
            #expect(throws: InsightError.badCursor) { try NewMessages.since(store, bad) }
        }
    }
}
