import AskChatsCore
import Foundation
import Testing
@testable import AskChats

@MainActor
struct VoicePlayerTests {
    @Test func playingOneClipStopsTheOtherAndOnlyOneIsActive() throws {
        let bench = try VoiceBench()
        let first = try bench.clip(1), second = try bench.clip(2)
        bench.player.toggle(first)
        let firstSound = try #require(bench.sound(of: first))
        #expect(bench.player.activeID == first.id && bench.player.isPlaying && firstSound.isPlaying)

        bench.player.toggle(second)
        #expect(bench.player.activeID == second.id && bench.player.isPlaying)
        #expect(!firstSound.isPlaying && firstSound.stops == 1)
        #expect(try #require(bench.sound(of: second)).isPlaying)
        bench.player.stop()
    }

    @Test func pauseKeepsThePositionAndPlayContinuesFromIt() throws {
        let bench = try VoiceBench()
        let clip = try bench.clip(1)
        bench.player.toggle(clip)
        let sound = try #require(bench.sound(of: clip))
        sound.currentTime = 4
        bench.player.toggle(clip)
        #expect(!bench.player.isPlaying && bench.player.position == 4 && bench.player.activeID == clip.id)
        bench.player.toggle(clip)
        #expect(bench.player.isPlaying && sound.currentTime == 4)
        bench.player.stop()
    }

    @Test func positionKeepsMovingWhileItPlays() async throws {
        let bench = try VoiceBench()
        let clip = try bench.clip(1)
        bench.player.toggle(clip)
        try #require(bench.sound(of: clip)).currentTime = 2.5
        // The player looks about ten times a second; a busy machine may be late, so wait for it.
        for _ in 0..<50 where bench.player.position != 2.5 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(bench.player.position == 2.5)
        bench.player.stop()
    }

    @Test func stopForgetsEverythingAboutTheClip() throws {
        let bench = try VoiceBench()
        let clip = try bench.clip(1)
        bench.player.toggle(clip)
        try #require(bench.sound(of: clip)).currentTime = 3
        bench.player.stop()
        #expect(bench.player.activeID == nil && !bench.player.isPlaying && bench.player.position == 0)
        #expect(try #require(bench.sound(of: clip)).stops == 1)
    }

    @Test func aFinishedClipRestsAtTheStartWhenNothingFollows() throws {
        let bench = try VoiceBench()
        let clip = try bench.clip(1)
        bench.player.toggle(clip)
        try #require(bench.sound(of: clip)).finish()
        #expect(bench.player.activeID == nil && !bench.player.isPlaying && bench.player.position == 0)
    }

    @Test func aFinishedClipGoesOnWithTheNextOne() throws {
        let bench = try VoiceBench()
        let first = try bench.clip(1), second = try bench.clip(2)
        bench.player.nextClip = { $0 == first.id ? second : nil }
        bench.player.toggle(first)
        try #require(bench.sound(of: first)).finish()
        #expect(bench.player.activeID == second.id && bench.player.isPlaying)
        try #require(bench.sound(of: second)).finish()
        #expect(bench.player.activeID == nil)
    }

    @Test func aPausedClipDoesNotGoOnByItself() throws {
        let bench = try VoiceBench()
        let first = try bench.clip(1), second = try bench.clip(2)
        bench.player.nextClip = { _ in second }
        bench.player.toggle(first)
        let sound = try #require(bench.sound(of: first))
        bench.player.toggle(first)
        sound.finish()
        // A pause is the user's: a late "finished" from the old sound must not start anything.
        #expect(!bench.player.isPlaying && bench.player.activeID == first.id)
        bench.player.stop()
    }

    @Test func seekingAnIdleClipMakesItTheActivePausedOne() throws {
        let bench = try VoiceBench()
        let first = try bench.clip(1), second = try bench.clip(2)
        bench.player.toggle(first)
        bench.player.seek(second, fraction: 0.5)
        #expect(bench.player.activeID == second.id && !bench.player.isPlaying && bench.player.position == 5)
        #expect(try #require(bench.sound(of: first)).stops == 1)
        bench.player.seek(second, fraction: 4)
        #expect(bench.player.position == 10)
        bench.player.seek(second, fraction: -1)
        #expect(bench.player.position == 0)
    }

    @Test func skippingMovesBySeconds() throws {
        let bench = try VoiceBench()
        let clip = try bench.clip(1)
        bench.player.toggle(clip)
        bench.player.skip(clip, by: 5)
        #expect(bench.player.position == 5)
        bench.player.skip(clip, by: -20)
        #expect(bench.player.position == 0)
        bench.player.stop()
    }

    @Test func speedCyclesAndStaysForTheNextClip() throws {
        let bench = try VoiceBench()
        let first = try bench.clip(1), second = try bench.clip(2)
        bench.player.toggle(first)
        bench.player.cycleRate()
        let firstSound = try #require(bench.sound(of: first))
        #expect(bench.player.rate == 1.5 && firstSound.rate == 1.5)
        bench.player.cycleRate()
        #expect(bench.player.rate == 2)
        bench.player.toggle(second)
        #expect(try #require(bench.sound(of: second)).rate == 2)
        bench.player.cycleRate()
        #expect(bench.player.rate == 1)
        bench.player.stop()
    }

    @Test func aFileThatCannotBeOpenedShowsAnErrorUntilTheNextTry() throws {
        let bench = try VoiceBench()
        let bad = try bench.clip(1), good = try bench.clip(2)
        bench.failures.insert(bench.fileName(of: bad))
        bench.player.toggle(bad)
        let failure = try #require(bench.player.failure)
        #expect(failure.id == bad.id && failure.message == VoiceFileError.damaged.errorDescription)
        #expect(bench.player.activeID == nil)
        bench.player.toggle(good)
        #expect(bench.player.failure == nil && bench.player.activeID == good.id)
        bench.player.stop()
    }

    @Test func aFileThatIsGoneSaysSo() throws {
        let bench = try VoiceBench()
        let clip = try #require(VoiceClip(bench.message(9, path: "201000000001/none.ogg"), hasMediaFolder: true))
        bench.player.toggle(clip)
        #expect(bench.player.failure?.message == VoiceFileError.missing.errorDescription)
    }

    @Test func aSoundThatWillNotStartIsAnError() throws {
        let bench = try VoiceBench()
        let clip = try bench.clip(1)
        bench.soundsRefuseToPlay = true
        bench.player.toggle(clip)
        #expect(bench.player.failure?.id == clip.id && bench.player.activeID == nil && !bench.player.isPlaying)
    }

    @Test func withoutAMediaFolderNothingPlays() {
        let player = VoicePlayer(media: nil)
        let message = Message(
            key: MessageKey(chatID: "c", stanzaID: "1"), isFromMe: false, sentAt: nil, kind: .voice, sourceType: "ptt")
        let clip = VoiceClip(message, hasMediaFolder: false)
        #expect(clip != nil)
        player.toggle(clip!)
        player.seek(clip!, fraction: 0.5)
        #expect(!player.canPlay && player.activeID == nil && player.failure == nil)
    }
}
