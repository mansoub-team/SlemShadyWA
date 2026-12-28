import Foundation
import Testing
@testable import AskChatsCore

@Suite struct ArchiveSafetyFixesTests {
    private func day(_ n: Int) -> Date {
        Date(timeIntervalSince1970: 1_760_000_000 + Double(n) * 86_400)
    }

    @Test func deduplicatedMergesFieldsAndKeepsNewerEdit() {
        let key = MessageKey(chatID: "201000000001@c.us", stanzaID: "s1")
        let m1 = Message(key: key, isFromMe: false, sentAt: day(1), kind: .image, sourceType: "image", text: nil,
                         media: MediaInfo(archivedPath: "a/pic.jpg"))
        let m2 = Message(key: key, isFromMe: false, sentAt: day(1), kind: .image, sourceType: "image", text: "caption",
                         media: MediaInfo(mimeType: "image/jpeg"))
        let deduped = MessageMerger.deduplicated([(m1, day(1)), (m2, day(1))])
        #expect(deduped.count == 1)
        #expect(deduped[0].message.text == "caption")
        #expect(deduped[0].message.media?.archivedPath == "a/pic.jpg")

        let e1 = Message(key: key, isFromMe: false, sentAt: day(1), kind: .text, sourceType: "chat", text: "old")
        let e2 = Message(key: key, isFromMe: false, sentAt: day(1), kind: .text, sourceType: "chat", text: "new")
        let dedupedEdit = MessageMerger.deduplicated([(e1, day(1)), (e2, day(2))])
        #expect(dedupedEdit[0].message.text == "new")
    }

    @Test func incomingUnknownOrSystemNeverOverwritesGoodText() {
        let key = MessageKey(chatID: "201000000001@c.us", stanzaID: "s2")
        let existing = StoredMessage(
            message: Message(key: key, isFromMe: false, sentAt: day(1), kind: .text, sourceType: "chat", text: "Important order 500 EGP"),
            seenAt: day(1))
        let unknownIncoming = Message(key: key, isFromMe: false, sentAt: day(1), kind: .unknown, sourceType: "unknown", text: "[placeholder]")
        let out1 = MessageMerger.merge(existing: existing, incoming: unknownIncoming, seenAt: day(2))
        #expect(out1.merged.message.text == "Important order 500 EGP")
        #expect(out1.merged.message.kind == .text)

        let systemIncoming = Message(key: key, isFromMe: false, sentAt: day(1), kind: .system, sourceType: "gp2", text: "system notice")
        let out2 = MessageMerger.merge(existing: existing, incoming: systemIncoming, seenAt: day(2))
        #expect(out2.merged.message.text == "Important order 500 EGP")
        #expect(out2.merged.message.kind == .text)
    }

    @Test func whitespaceOnlyIncomingTextDoesNotReplaceGoodText() {
        let key = MessageKey(chatID: "201000000001@c.us", stanzaID: "s3")
        let cleaned = MessageMerger.cleaned(Message(key: key, isFromMe: false, sentAt: day(1), kind: .text, sourceType: "chat", text: "   \n\t  "))
        #expect(cleaned.text == nil)
    }

    @Test func returningMessageOnNextSyncClearsInferredDeletion() {
        let key = MessageKey(chatID: "201000000001@c.us", stanzaID: "s4")
        let first = StoredMessage(
            message: Message(key: key, isFromMe: false, sentAt: day(1), kind: .text, sourceType: "chat", text: "Hello"),
            seenAt: day(1))
        let vanished = MessageMerger.merge(
            existing: first,
            incoming: Message(key: key, isFromMe: false, sentAt: day(1), kind: .text, sourceType: "chat", text: nil),
            seenAt: day(2))
        #expect(vanished.merged.message.isDeletedAtSource == true)
        #expect(vanished.merged.vanishedAt == day(2))

        let returned = MessageMerger.merge(
            existing: vanished.merged,
            incoming: Message(key: key, isFromMe: false, sentAt: day(1), kind: .text, sourceType: "chat", text: "Hello"),
            seenAt: day(3))
        #expect(returned.merged.message.isDeletedAtSource == false)
        #expect(returned.merged.vanishedAt == nil)
        #expect(returned.restored == true)
    }

    @Test func arabicMorningTimestampWithAlifBeforeFathatanParses() {
        let line = "26/12/2026, 9:15 صباحاً - Ahmed: سلام"[...]
        let header = ExportHeader(line)
        #expect(header != nil)
        #expect(header?.hour == 9)
        #expect(header?.minute == 15)
    }

    @Test func adjacentMinuteAndroidMessagesAreNotCollapsed() {
        let t1 = 1_760_000_000.0
        let t2 = t1 + 60.0
        let probe = ExportProbe(time: t1, isToTheMinute: true, isFromMe: false, kind: .text, text: "ok")
        let syncedNextMin = ExportProbe(time: t2, isToTheMinute: false, isFromMe: false, kind: .text, text: "ok")
        let androidNextMin = ExportProbe(time: t2, isToTheMinute: true, isFromMe: false, kind: .text, text: "ok")
        #expect(ExportMatcher.pair([probe], with: [syncedNextMin]).isEmpty)
        #expect(ExportMatcher.pair([probe], with: [androidNextMin]).isEmpty)
    }
}
