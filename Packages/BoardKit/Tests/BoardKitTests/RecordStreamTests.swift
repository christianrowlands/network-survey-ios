import BoardProtocol
import Foundation
import SwiftProtobuf
import Testing
@testable import BoardKit

/// The firmware's protocol 1.1 fixtures (copied into BoardProtocol's tests by
/// scripts/sync-proto.sh), read in place so both packages test the same bytes.
func protoFixture<M: Message>(_ name: String, as type: M.Type) throws -> M {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("../../../BoardProtocol/Tests/BoardProtocolTests/Fixtures/\(name).bin")
    return try M(serializedBytes: Data(contentsOf: url))
}

func helloResult(_ name: String = "control_response_hello_acked") throws -> NSBHelloResult {
    guard case .hello(let result)? = try protoFixture(name, as: NSBControlResponse.self).payload else {
        throw BoardTransportError.malformedResponse
    }
    return result
}

/// One framed Records notification carrying `batch`.
func notification(_ batch: NSBRecordBatch, sequence: UInt16) throws -> Data {
    BoardFraming.encode(sequence: sequence, messages: [try batch.serializedData()])
}

func numbered(_ first: UInt32, count: Int, backlog: Bool = false) -> NSBRecordBatch {
    .with {
        $0.timeSynced = true
        $0.firstRseq = first
        $0.backlog = backlog
        $0.records = (0..<count).map { offset in
            .with { $0.ble = .with { $0.boardTimeMs = 1_800_000_000_000 + UInt64(offset); $0.rssiLast = -60 } }
        }
    }
}

private let stream: UInt32 = 0x5EED_1234
private let saved = RecordStreamPosition(streamID: stream, through: 1000)

@Suite("Record stream (acked delivery)")
struct RecordStreamTests {
    // MARK: - Tracker: the worked example of protocol.md section 8

    @Test("The worked example: resume, live first, backlog, ack point and Status")
    func workedExample() throws {
        var tracker = RecordStreamTracker(saved: saved)
        let begun = tracker.begin(try helloResult())
        #expect(begun.lost == 0 && !begun.restarted)  // 950 is not above 1001.
        #expect(tracker.through == 1000 && tracker.boardNextRseq == 1400)

        let live = try protoFixture("record_batch_live", as: NSBRecordBatch.self)
        #expect(tracker.accept(firstRseq: live.firstRseq, count: live.records.count) == [0])
        #expect(tracker.through == 1000 && tracker.position.received == [1400...1400])

        let backlog = try protoFixture("record_batch_backlog", as: NSBRecordBatch.self)
        #expect(tracker.accept(firstRseq: backlog.firstRseq, count: backlog.records.count) == [0, 1])
        #expect(tracker.through == 1002)
        #expect(tracker.accept(firstRseq: 1003, count: 10) == Array(0..<10))
        #expect(tracker.through == 1012 && tracker.position.received == [1400...1400])  // 1400 cannot be acked yet.

        let status = try protoFixture("board_status_acked", as: NSBBoardStatus.self)
        let noted = tracker.noteStatus(status)
        #expect(noted.lost == 0 && !noted.restarted && tracker.boardNextRseq == 1420)
        #expect(tracker.through == 1012 && !tracker.drained)
    }

    @Test("Records the ring overwrote are counted once, exactly")
    func lossFromFirstAvailable() throws {
        var tracker = RecordStreamTracker(saved: saved)
        var result = try helloResult()
        result.firstAvailableRseq = 1100
        // protocol.md: 1001 to 1099 are lost, 99 records.
        #expect(tracker.begin(result).lost == 99)
        #expect(tracker.through == 1099)

        // Records that did arrive inside a later gap are not lost.
        #expect(tracker.accept(firstRseq: 1150, count: 11).count == 11)  // 1150...1160
        var status = try protoFixture("board_status_acked", as: NSBBoardStatus.self)
        status.firstAvailableRseq = 1200
        #expect(tracker.noteStatus(status).lost == 100 - 11)
        #expect(tracker.through == 1199 && tracker.position.received.isEmpty)
        // The same first_available again changes nothing.
        #expect(tracker.noteStatus(status).lost == 0)
    }

    @Test("A gap that ends inside a received range moves through past the range")
    func lossThenAbsorb() {
        var tracker = RecordStreamTracker(saved: RecordStreamPosition(streamID: stream, through: 10))
        _ = tracker.accept(firstRseq: 20, count: 10)  // 20...29
        var status = NSBBoardStatus()
        status.streamID = stream
        status.firstAvailableRseq = 25
        #expect(tracker.noteStatus(status).lost == 9)  // 11...19
        #expect(tracker.through == 29 && tracker.position.received.isEmpty)
    }

    @Test("Duplicates are dropped: a resend, an overlap and live records sent again as backlog")
    func duplicates() {
        var tracker = RecordStreamTracker(saved: RecordStreamPosition(streamID: stream, through: 100))
        #expect(tracker.accept(firstRseq: 101, count: 5) == [0, 1, 2, 3, 4])
        #expect(tracker.accept(firstRseq: 101, count: 5).isEmpty)
        #expect(tracker.accept(firstRseq: 104, count: 4) == [2, 3])  // 106, 107 are new.
        #expect(tracker.through == 107)
        // Live 200...204 arrive ahead of the backlog, then the link drops.
        #expect(tracker.accept(firstRseq: 200, count: 5).count == 5)
        // Next connection: backlog from 108 runs through 199 and on into 200...204 again.
        #expect(tracker.accept(firstRseq: 108, count: 92).count == 92)
        #expect(tracker.accept(firstRseq: 200, count: 8) == [5, 6, 7])
        #expect(tracker.through == 207 && tracker.position.received.isEmpty)
    }

    @Test("Ranges merge when they touch, and stay sorted")
    func rangeMerging() {
        var tracker = RecordStreamTracker(saved: RecordStreamPosition(streamID: stream, through: 0))
        _ = tracker.accept(firstRseq: 50, count: 5)  // 50...54
        _ = tracker.accept(firstRseq: 30, count: 5)  // 30...34
        _ = tracker.accept(firstRseq: 55, count: 5)  // touches 50...54
        _ = tracker.accept(firstRseq: 33, count: 10)  // overlaps 30...34
        #expect(tracker.position.received == [30...42, 50...59])
        _ = tracker.accept(firstRseq: 1, count: 29)
        #expect(tracker.through == 42 && tracker.position.received == [50...59])
    }

    @Test("Another stream means the board restarted: an unknown loss, then counting starts over")
    func restart() throws {
        var tracker = RecordStreamTracker(saved: RecordStreamPosition(streamID: 0xABCD, through: 5000))
        let begun = tracker.begin(try helloResult())
        #expect(begun.restarted)
        // The new stream's records 1 to 949 were overwritten before this phone got them.
        #expect(begun.lost == 949)
        #expect(tracker.streamID == stream && tracker.through == 949)
    }

    @Test("With nothing saved, records below first_available are not called lost")
    func firstContact() throws {
        var tracker = RecordStreamTracker(saved: nil)
        let begun = tracker.begin(try helloResult())
        #expect(begun.lost == 0 && !begun.restarted)
        #expect(tracker.streamID == stream && tracker.through == 949)
        #expect(tracker.position.resumeFromRseq == 950)
    }

    @Test("Drained: idle and every stored record arrived")
    func drained() throws {
        var tracker = RecordStreamTracker(saved: RecordStreamPosition(streamID: stream, through: 1412))
        var status = try protoFixture("board_status_storage_full", as: NSBBoardStatus.self)
        status.firstAvailableRseq = 1413
        _ = tracker.noteStatus(status)
        #expect(!tracker.drained)
        _ = tracker.accept(firstRseq: 1413, count: 7)
        #expect(tracker.through == 1419 && tracker.drained)
        status.state = .surveying
        _ = tracker.noteStatus(status)
        #expect(!tracker.drained)
    }

    @Test("Malformed numbering cannot overflow")
    func overflow() {
        var tracker = RecordStreamTracker(saved: RecordStreamPosition(streamID: stream, through: .max - 2))
        #expect(tracker.accept(firstRseq: .max - 1, count: 5) == [0, 1])
        #expect(tracker.through == .max)
        #expect(tracker.accept(firstRseq: 0, count: 3).isEmpty)
    }

    // MARK: - Ack cadence

    @Test("Acks go out about once a second while through moves, and at once when drained")
    func ackCadence() {
        var schedule = RecordAckSchedule(interval: .seconds(1))
        let t0 = ContinuousClock.now
        let at1000 = RecordStreamPosition(streamID: stream, through: 1000)
        #expect(!schedule.isDue(RecordStreamPosition(streamID: stream, through: 0), drained: false, now: t0))
        #expect(schedule.isDue(at1000, drained: false, now: t0))
        schedule.sent(at1000, at: t0)
        #expect(!schedule.isDue(at1000, drained: false, now: t0 + .seconds(5)))  // Through did not move.
        let at1012 = RecordStreamPosition(streamID: stream, through: 1012)
        #expect(!schedule.isDue(at1012, drained: false, now: t0 + .milliseconds(400)))
        #expect(schedule.isDue(at1012, drained: true, now: t0 + .milliseconds(400)))
        #expect(schedule.isDue(at1012, drained: false, now: t0 + .seconds(1)))
        // A refused ack is not retried before the interval.
        let at1020 = RecordStreamPosition(streamID: stream, through: 1020)
        var refused = schedule
        refused.failed(at: t0 + .seconds(1))
        #expect(!refused.isDue(at1020, drained: false, now: t0 + .milliseconds(1500)))
        #expect(refused.isDue(at1020, drained: false, now: t0 + .seconds(2)))
        // A new stream starts low again and is due.
        schedule.sent(at1012, at: t0 + .seconds(1))
        #expect(schedule.isDue(RecordStreamPosition(streamID: 7, through: 3), drained: false, now: t0 + .seconds(2)))
    }

    // MARK: - Encoding

    @Test("Hello and AckRecords encode exactly as the firmware's fixtures")
    func encoding() throws {
        var hello = NSBControlRequest()
        hello.requestID = 1
        hello.command = .hello(.current(appVersion: "1.1.0", resumeFrom: saved, locationWindowSeconds: 7200))
        #expect(try hello.serializedData() == (try protoFixture("control_request_hello_acked", as: NSBControlRequest.self).serializedData()))
        var ack = NSBControlRequest()
        ack.command = .ackRecords(.with { $0.streamID = stream; $0.throughRseq = 1012 })
        #expect(try ack.serializedData() == Data([0x6A, 0x08, 0x0D, 0x34, 0x12, 0xED, 0x5E, 0x10, 0xF4, 0x07]))
        // Nothing saved: resume from everything.
        let fresh = NSBHello.current(appVersion: "1.1.0", resumeFrom: nil, locationWindowSeconds: 7200)
        #expect(fresh.recordsAck && fresh.streamID == 0 && fresh.resumeFromRseq == 0)
    }

    // MARK: - Decoder

    @Test("1.0 connection: batches pass through untouched and frame gaps count")
    func decoderWithoutAcks() throws {
        var decoder = BoardNotificationDecoder()
        var result = try helloResult()
        result.recordsAck = false  // A 1.0 board, or one that said no.
        decoder.beginAckedDelivery(result, requested: true, saved: saved)
        #expect(!decoder.isAckedDelivery)
        let batches = try decoder.decodeRecords(notification(numbered(1001, count: 3), sequence: 0), receivedAt: Date())
        let again = try decoder.decodeRecords(notification(numbered(1001, count: 3), sequence: 3), receivedAt: Date())
        #expect(batches.first?.batch.records.count == 3 && again.first?.batch.records.count == 3)
        #expect(again.first?.missedNotifications == 2)
        #expect(decoder.takeStreamUpdate() == nil)
        // The phone did not ask: also 1.0, whatever the board says.
        decoder.beginAckedDelivery(try helloResult(), requested: false, saved: saved)
        #expect(!decoder.isAckedDelivery)
    }

    @Test("Acked connection: fixtures decode, duplicates go, gaps do not count, losses are reported")
    func decoderWithAcks() throws {
        var decoder = BoardNotificationDecoder()
        decoder.beginAckedDelivery(try helloResult(), requested: true, saved: saved)
        #expect(decoder.isAckedDelivery)
        #expect(decoder.takeStreamUpdate() == RecordStreamUpdate(position: saved, boardNextRseq: 1400))

        let backlog = try protoFixture("record_batch_backlog", as: NSBRecordBatch.self)
        let live = try protoFixture("record_batch_live", as: NSBRecordBatch.self)
        let first = try decoder.decodeRecords(notification(live, sequence: 0), receivedAt: Date())
        #expect(first.first?.batch.records.count == 1 && first.first?.isBacklog == false)
        let second = try decoder.decodeRecords(notification(backlog, sequence: 5), receivedAt: Date())
        #expect(second.first?.isBacklog == true && second.first?.missedNotifications == 0)
        // The same backlog again (a resend) yields nothing.
        #expect(try decoder.decodeRecords(notification(backlog, sequence: 6), receivedAt: Date()).isEmpty)
        let taken = decoder.takeStreamUpdate()
        let update = try #require(taken)
        #expect(update.position == RecordStreamPosition(streamID: stream, through: 1002, received: [1400...1400]))
        #expect(update.duplicateRecords == 2 && update.lostRecords == 0)

        var status = try protoFixture("board_status_acked", as: NSBBoardStatus.self)
        status.firstAvailableRseq = 1013  // The board overwrote 1003 to 1012.
        _ = try decoder.decodeStatus(BoardFraming.encode(sequence: 0, messages: [try status.serializedData()]))
        let afterStatus = decoder.takeStreamUpdate()
        let lost = try #require(afterStatus)
        #expect(lost.lostRecords == 10 && lost.position.through == 1012 && lost.boardNextRseq == 1420)

        // A new connection keeps the stream, but acked delivery waits for the next HelloResult.
        decoder.reset()
        #expect(!decoder.isAckedDelivery && decoder.streamPosition?.through == 1012)
    }

    @Test("With no survey consuming, acked records are withheld: not passed on, marked or acked")
    func decoderWithholds() throws {
        var decoder = BoardNotificationDecoder()
        decoder.beginAckedDelivery(try helloResult(), requested: true, saved: saved)
        _ = decoder.takeStreamUpdate()
        let held = try decoder.decodeRecords(notification(numbered(1001, count: 5), sequence: 0), receivedAt: Date(), consumed: false)
        #expect(held.isEmpty && decoder.withheldRecords == 5)
        let withheld = decoder.takeStreamUpdate()
        let update = try #require(withheld)
        #expect(update.withheldRecords == 5 && update.position == saved)  // through did not move.
        // Records it already had are not counted as withheld.
        _ = try decoder.decodeRecords(notification(numbered(990, count: 5), sequence: 1), receivedAt: Date(), consumed: false)
        #expect(decoder.withheldRecords == 5)
        // Once a survey consumes, the same records are taken.
        let taken = try decoder.decodeRecords(notification(numbered(1001, count: 5), sequence: 2), receivedAt: Date())
        #expect(taken.first?.batch.records.count == 5 && decoder.streamPosition?.through == 1005)
        // A new HelloResult starts the count again.
        decoder.beginAckedDelivery(try helloResult(), requested: true, saved: saved)
        #expect(decoder.withheldRecords == 0)
        // Without acked delivery the board already freed them: they pass as in 1.0.
        var plain = BoardNotificationDecoder()
        let passed = try plain.decodeRecords(notification(numbered(1, count: 3), sequence: 0), receivedAt: Date(), consumed: false)
        #expect(passed.first?.batch.records.count == 3)
    }

    @Test("Skip discards what has not arrived through next_rseq - 1, and the ack goes out at once")
    func skip() throws {
        var decoder = BoardNotificationDecoder()
        decoder.beginAckedDelivery(try helloResult(), requested: true, saved: saved)  // next_rseq 1400
        _ = try decoder.decodeRecords(notification(numbered(1001, count: 10), sequence: 0), receivedAt: Date())
        _ = try decoder.decodeRecords(notification(numbered(1100, count: 50), sequence: 1), receivedAt: Date())
        _ = decoder.takeStreamUpdate()
        // 1011 to 1399 minus the 50 that arrived.
        #expect(decoder.discardUnsent() == 339)
        let skipped = decoder.takeStreamUpdate()
        let update = try #require(skipped)
        #expect(update.discardedRecords == 339 && update.lostRecords == 0)
        #expect(update.position == RecordStreamPosition(streamID: stream, through: 1399))
        #expect(decoder.discardUnsent() == 0)
        // Records sent after the skip are duplicates.
        #expect(try decoder.decodeRecords(notification(numbered(1300, count: 3), sequence: 2), receivedAt: Date()).isEmpty)

        var schedule = RecordAckSchedule(interval: .seconds(1))
        let t0 = ContinuousClock.now
        schedule.sent(saved, at: t0)
        #expect(!schedule.isDue(update.position, drained: false, now: t0 + .milliseconds(100)))
        schedule.expedite()
        #expect(schedule.isDue(update.position, drained: false, now: t0 + .milliseconds(100)))
        schedule.sent(update.position, at: t0 + .milliseconds(100))
        #expect(!schedule.urgent)
    }

    @Test("A new stream announced by Status mid-connection: counting and acks start over, nothing dropped")
    func streamChangeOnConnection() throws {
        var decoder = BoardNotificationDecoder()
        decoder.beginAckedDelivery(try helloResult(), requested: true, saved: saved)
        _ = try decoder.decodeRecords(notification(numbered(1001, count: 399), sequence: 0), receivedAt: Date())
        _ = decoder.takeStreamUpdate()
        var schedule = RecordAckSchedule(interval: .seconds(1))
        let t0 = ContinuousClock.now
        schedule.sent(try #require(decoder.streamPosition), at: t0)
        // The board passes the last rseq: a Status with the new stream comes before its Records.
        var status = try protoFixture("board_status_acked", as: NSBBoardStatus.self)
        status.streamID = 0x0BAD_CAFE
        status.firstAvailableRseq = 1
        status.nextRseq = 1
        _ = try decoder.decodeStatus(BoardFraming.encode(sequence: 0, messages: [try status.serializedData()]))
        let taken = decoder.takeStreamUpdate()
        let changed = try #require(taken)
        #expect(changed.restarted && changed.lostRecords == 0)
        #expect(changed.position == RecordStreamPosition(streamID: 0x0BAD_CAFE, through: 0))
        let fresh = try decoder.decodeRecords(notification(numbered(1, count: 4), sequence: 1), receivedAt: Date())
        #expect(fresh.first?.batch.records.count == 4 && decoder.streamPosition?.through == 4)
        // The old stream's high ack does not hold back the new stream's first one.
        #expect(schedule.isDue(try #require(decoder.streamPosition), drained: false, now: t0 + .seconds(1)))
    }

    // MARK: - Persistence

    @Test("Positions survive in UserDefaults, per board")
    func userDefaultsStore() throws {
        let suite = "RecordStreamTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let board = BoardID(rawValue: "NS-02005E00ABCD"), other = BoardID(rawValue: "NS-02005E00ABCE")
        let position = RecordStreamPosition(streamID: stream, through: 1012, received: [1400...1400])
        UserDefaultsRecordStreamStore(defaults: defaults).save(position, for: board)
        // A new store (an app relaunch) reads it back.
        let reopened = UserDefaultsRecordStreamStore(defaults: defaults)
        #expect(reopened.load(board) == position && reopened.load(other) == nil)
        reopened.remove(board)
        #expect(UserDefaultsRecordStreamStore(defaults: defaults).load(board) == nil)
    }
}
