import Foundation
import Testing
@testable import AskChatsCore

private func archive(_ count: Int) throws -> (ArchiveStore, Scratch, MediaFolder) {
    let store = try memoryStore()
    let messages = (1...count).map { number in
        message("m\(number)", at: day(Double(number)), kind: .image, media: MediaInfo(mimeType: "image/jpeg"))
    }
    _ = try store.merge(PullBatch(messages: messages), into: accountA, at: day(0))
    let scratch = try Scratch()
    return (store, scratch, MediaFolder(root: scratch.path("media")))
}

private func fetch(
    _ store: ArchiveStore, _ folder: MediaFolder, _ reader: any SourceReader, limit: Int = 100,
    bytes: Int64 = MediaPace().bytes,
    onSleep: @escaping @Sendable (Duration) -> Void = { _ in }
) async throws -> MediaSyncResult {
    try await MediaSync.fetchMissing(
        account: accountA, reader: reader, store: store, folder: folder, kinds: [.image],
        pace: MediaPace(files: limit, bytes: bytes), sleep: { onSleep($0) })
}

/// Answers a whole round at a time, as a browser tab does.
private actor RoundReader: SourceReader {
    private(set) var rounds: [[String]] = []
    let answer: @Sendable (_ round: Int, _ stanzas: [String]) throws -> [FileOutcome]
    init(answer: @escaping @Sendable (Int, [String]) throws -> [FileOutcome]) { self.answer = answer }

    nonisolated var largestFile: Int { 1_000 }
    func currentAccount() -> AccountID { accountA }
    func syncState() -> SyncState { SyncState(isConnected: true, isSyncing: false, newestMessageAt: nil) }
    func pull(options: PullOptions, into sink: any PullSink) {}
    func files(for requests: [MediaRequest]) throws -> [FileOutcome] {
        rounds.append(requests.map(\.key.stanzaID))
        return try answer(rounds.count, requests.map(\.key.stanzaID))
    }
}

private func request(_ id: Int, bytes: Int64?) -> MediaRequest {
    MediaRequest(
        id: Int64(id), key: MessageKey(chatID: chatOne, stanzaID: "\(id)"), isFromMe: false, senderID: nil, kind: .image,
        media: MediaInfo(mimeType: "image/jpeg", byteCount: bytes), sentAt: nil)
}

private actor Asked {
    private(set) var stanzas: [String] = []
    func add(_ stanza: String) -> Int { stanzas.append(stanza); return stanzas.count }
}

private let picture = MediaFile(data: Data("invented".utf8), fileExtension: "jpg")

@Suite struct SetupMediaSyncTests {
    @Test func savesNewestFirstAndCountsTheRest() async throws {
        let (store, _, folder) = try archive(5)
        let asked = Asked()
        var reader = SetupFakeReader()
        reader.files = { request in
            _ = await asked.add(request.key.stanzaID)
            if request.key.stanzaID == "m4" { throw SourceError.fileUnavailable }
            return picture
        }
        let result = try await fetch(store, folder, reader, limit: 3)
        #expect(result == MediaSyncResult(saved: 2, unavailable: 1, remaining: 2))
        #expect(await asked.stanzas == ["m5", "m4", "m3"])
        let next = try store.mediaWanted(account: accountA, kinds: [.image], limit: 10)
        #expect(next.map(\.key.stanzaID) == ["m2", "m1"])
        let later = try store.mediaWanted(account: accountA, kinds: [.image], limit: 10, now: .now + 2 * 86_400)
        #expect(later.map(\.key.stanzaID) == ["m4", "m2", "m1"])
    }

    @Test func stopsWhenWhatsAppIsNoLongerReadyWithoutBlamingTheFiles() async throws {
        let (store, _, folder) = try archive(3)
        let asked = Asked()
        var reader = SetupFakeReader()
        reader.files = { request in
            if await asked.add(request.key.stanzaID) > 1 { throw SourceError.notReady(.needsWhatsAppTab) }
            return picture
        }
        let result = try await fetch(store, folder, reader)
        #expect(result.saved == 1 && result.unavailable == 0 && result.remaining == 2)
        #expect(result.stopped == .sourceNotReady("Open web.whatsapp.com in this browser first."))
    }

    @Test func aSourceThatKeepsFailingIsNotAskedForever() async throws {
        let (store, _, folder) = try archive(8)
        var reader = SetupFakeReader()
        reader.files = { _ in throw SourceError.scriptFailed("no") }
        let result = try await fetch(store, folder, reader)
        #expect(result.unavailable == 4 && result.remaining == 4)
        #expect(result.stopped != nil)
        reader.state = { _ in SyncState(isConnected: false, isSyncing: false, newestMessageAt: nil) }
        #expect(try await fetch(store, folder, reader).unavailable == 0)
    }

    @Test func stopsOnCancellation() async throws {
        let (store, _, folder) = try archive(3)
        var reader = SetupFakeReader()
        reader.files = { _ in throw CancellationError() }
        let result = try await fetch(store, folder, reader)
        #expect(result == MediaSyncResult(remaining: 3, stopped: .cancelled))
    }

    @Test func readsNothingFromANumberThatIsOffOrNotTheOneSignedIn() async throws {
        let (store, _, folder) = try archive(1)
        var reader = SetupFakeReader()
        reader.account = { _ in accountB }
        await #expect(throws: SourceError.accountChanged(expected: accountA, found: accountB)) {
            try await fetch(store, folder, reader)
        }
        try store.setMode(.never, for: accountA)
        await #expect(throws: BackupError.numberIsOff(accountA)) { try await fetch(store, folder, reader) }
    }

    @Test func filesAreAskedForInRoundsWithAPauseBetween() async throws {
        let (store, _, folder) = try archive(30)
        let reader = RoundReader { _, stanzas in stanzas.map { _ in .file(picture) } }
        let pauses = Pauses()
        let result = try await fetch(store, folder, reader, onSleep: { pauses.add($0) })
        #expect(result == MediaSyncResult(saved: 30))
        // A megabyte is assumed when WhatsApp gives no size, and one round holds six.
        #expect(await reader.rounds.map(\.count) == [6, 6, 6, 6, 6])
        #expect(await reader.rounds.first == ["m30", "m29", "m28", "m27", "m26", "m25"])
        #expect(pauses.all == Array(repeating: .seconds(1), count: 4))
    }

    @Test func filesThereWasNoTimeForAreAskedForAgain() async throws {
        let (store, _, folder) = try archive(4)
        let reader = RoundReader { round, stanzas in
            stanzas.enumerated().map { round == 1 && $0.offset > 1 ? .notTried : .file(picture) }
        }
        #expect(try await fetch(store, folder, reader) == MediaSyncResult(saved: 4))
        #expect(await reader.rounds == [["m4", "m3", "m2", "m1"], ["m2", "m1"]])
    }

    @Test func aRoundThatFailsAsAWholeIsRepeatedOneByOne() async throws {
        let (store, _, folder) = try archive(3)
        let reader = RoundReader { _, stanzas in
            if stanzas.contains("m2") { throw SourceError.scriptFailed("no") }
            return stanzas.map { _ in .file(picture) }
        }
        #expect(try await fetch(store, folder, reader) == MediaSyncResult(saved: 2, unavailable: 1))
        #expect(await reader.rounds == [["m3", "m2", "m1"], ["m3"], ["m2"], ["m1"]])
    }

    @Test func requestsWhoseAnswerWasLostCountAgainstTheLimit() async throws {
        // Four were asked for together and may all have been downloaded, so only one more may follow.
        for (limit, bytes) in [(5, MediaPace().bytes), (100, 5 * 1024 * 1024 as Int64)] {
            let (store, _, folder) = try archive(4)
            let reader = RoundReader { _, stanzas in
                if stanzas.count > 1 { throw SourceError.scriptFailed("no") }
                return stanzas.map { _ in .file(picture) }
            }
            let pauses = Pauses()
            let result = try await fetch(store, folder, reader, limit: limit, bytes: bytes, onSleep: { pauses.add($0) })
            #expect(result == MediaSyncResult(saved: 1, remaining: 3))
            #expect(await reader.rounds == [["m4", "m3", "m2", "m1"], ["m4"]])
            #expect(pauses.all == [.seconds(1)], "The first repeat waits like any other request.")
        }
    }

    @Test func aLongRunOfExpiredFilesEndsTheSearch() async throws {
        let (store, _, folder) = try archive(50)
        let reader = RoundReader { _, stanzas in stanzas.map { _ in .unavailable } }
        let result = try await fetch(store, folder, reader)
        #expect(result == MediaSyncResult(unavailable: 30, remaining: 20, stopped: .expired))
    }

    @Test func oneSyncAsksForALimitedNumberOfFilesAndBytes() {
        let reader = RoundReader { _, _ in [] }
        let wanted = (1...10).map { request($0, bytes: 400) }
        func ids(_ pace: MediaPace, _ wanted: [MediaRequest]) -> [Int64] {
            MediaSync.batch(wanted, pace: pace, for: reader).map(\.id)
        }
        #expect(ids(MediaPace(files: 3), wanted) == [1, 2, 3])
        #expect(ids(MediaPace(bytes: 1_000), wanted) == [1, 2])
        #expect(ids(MediaPace(bytes: 10), wanted) == [1])
        // Too large to be fetched at all, so it takes nothing from the others.
        #expect(ids(MediaPace(files: 2, bytes: 1_000), [request(0, bytes: 5_000)] + wanted) == [0, 1, 2])
    }

    @Test func aRoundIsSmallerWhenFilesAreLarge() {
        let megabyte: Int64 = 1024 * 1024
        func count(_ bytes: Int64) -> Int { MediaSync.round((1...20).map { request($0, bytes: bytes) }[...]).count }
        #expect(count(1_000) == 12 && count(2 * megabyte) == 3 && count(20 * megabyte) == 1)
    }
}

private final class Pauses: @unchecked Sendable {
    private let lock = NSLock()
    private var found: [Duration] = []
    var all: [Duration] { lock.withLock { found } }
    func add(_ pause: Duration) { lock.withLock { found.append(pause) } }
}
