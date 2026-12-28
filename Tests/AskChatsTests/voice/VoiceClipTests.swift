import AskChatsCore
import Foundation
import Testing
@testable import AskChats

@MainActor
struct VoiceClipTests {
    private func message(_ number: Int, kind: MessageKind, path: String?) -> Message {
        Message(
            key: MessageKey(chatID: "chat", stanzaID: "m\(number)"), isFromMe: false, sentAt: nil, kind: kind,
            sourceType: kind.rawValue, text: kind == .text ? "hello" : nil,
            media: kind == .text ? nil : MediaInfo(duration: 12, archivedPath: path))
    }

    private func row(_ number: Int, _ kind: MessageKind, path: String? = "a/b.ogg") -> TimelineRow {
        .message(DemoRecords.message(rowID: Int64(number), message(number, kind: kind, path: path)), showsSender: false)
    }

    @Test func onlySavedVoiceAndAudioGetAPlayer() {
        #expect(VoiceClip(message(1, kind: .voice, path: "a/b.ogg"), hasMediaFolder: true)?.duration == 12)
        #expect(VoiceClip(message(2, kind: .audio, path: "a/b.mp3"), hasMediaFolder: true)?.kind == .audio)
        #expect(VoiceClip(message(3, kind: .voice, path: nil), hasMediaFolder: true) == nil)
        #expect(VoiceClip(message(4, kind: .image, path: "a/b.jpg"), hasMediaFolder: true) == nil)
        #expect(VoiceClip(message(5, kind: .text, path: nil), hasMediaFolder: true) == nil)
    }

    @Test func withoutAFolderEveryVoiceMessageGetsAPlayerThatExplainsItself() {
        #expect(VoiceClip(message(1, kind: .voice, path: nil), hasMediaFolder: false)?.path == "")
        #expect(VoiceClip(message(2, kind: .image, path: nil), hasMediaFolder: false) == nil)
    }

    @Test func theNextSavedVoiceMessageFollowsAcrossADayLine() {
        let rows: [TimelineRow] = [row(1, .voice), .day(Date()), row(2, .audio), row(3, .text), row(4, .voice)]
        #expect(VoiceQueue.next(after: message(1, kind: .voice, path: nil).key, in: rows)?.id.stanzaID == "m2")
    }

    @Test func nothingFollowsWhenTheNextMessageIsNotASavedVoiceMessage() {
        let rows: [TimelineRow] = [row(1, .voice), row(2, .text), row(3, .voice), row(4, .voice, path: nil), row(5, .voice)]
        #expect(VoiceQueue.next(after: message(1, kind: .voice, path: nil).key, in: rows) == nil)
        #expect(VoiceQueue.next(after: message(3, kind: .voice, path: nil).key, in: rows) == nil)
        #expect(VoiceQueue.next(after: message(5, kind: .voice, path: nil).key, in: rows) == nil)
        #expect(VoiceQueue.next(after: message(99, kind: .voice, path: nil).key, in: rows) == nil)
    }
}
