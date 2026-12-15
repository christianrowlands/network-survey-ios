import BoardProtocol
import Foundation
import Synchronization
import Testing
@testable import BoardKit

/// Protocol 1.1 acked delivery end to end: BoardManager on BLEBoardTransport
/// on a simulated central whose board numbers, keeps and resends records.
@Suite("Acked delivery over BLE", .timeLimit(.minutes(1)))
@MainActor
struct AckedDeliveryTests {
    nonisolated static let timing = BLEBoardTransport.Timing(
        connect: .seconds(2), gattStep: .seconds(2), pairing: .seconds(2), writeReady: .seconds(1),
        discoveryExpiry: .seconds(2), ackInterval: .milliseconds(100)
    )

    /// One phone: its transport, manager and the stores that outlive an app launch.
    @MainActor
    struct Phone {
        let central: SimulatedBLECentral
        let transport: BLEBoardTransport
        let manager: BoardManager

        init(
            central: SimulatedBLECentral, known: InMemoryKnownBoardStore, streams: InMemoryRecordStreamStore,
            drainStallLimit: Duration = .seconds(5)
        ) {
            self.central = central
            transport = BLEBoardTransport(central: central, store: known, streamStore: streams, timing: AckedDeliveryTests.timing)
            manager = BoardManager(
                transport: transport, appVersion: "test", reconnectPolicy: BoardManagerTests.fastReconnect,
                resplitGrace: .milliseconds(50), drainStallLimit: drainStallLimit
            )
        }

        var id: BoardID { central.boardIDs[0] }
        var counters: BoardCounters { manager.counters(for: id) }
        var through: UInt32 { manager.boards[id]?.recordStream?.position.through ?? 0 }

        /// Simulated time in 100 ms steps with real pauses, so acks (100 ms
        /// apart in real time) and reconnects keep up.
        func advance(byMs ms: UInt64, pause: Duration = .milliseconds(10)) async {
            var remaining = ms
            while remaining > 0 {
                let step = min(remaining, 100)
                central.advance(byMs: step)
                remaining -= step
                try? await Task.sleep(for: pause)
            }
        }
    }

    let known = InMemoryKnownBoardStore()
    let streams = InMemoryRecordStreamStore()

    func phone(
        _ central: SimulatedBLECentral? = nil, acked: Bool = true, capacity: Int = 4000, drainStallLimit: Duration = .seconds(5)
    ) -> Phone {
        let central = central ?? SimulatedBLECentral(boardCount: 1, seed: 21)
        if acked { central.enableAckedDelivery(on: central.boardIDs[0], capacity: capacity) }
        return Phone(central: central, known: known, streams: streams, drainStallLimit: drainStallLimit)
    }

    @Test("Records flow, acks come about once per interval and free the board's storage")
    func ackCadence() async throws {
        let phone = phone()
        let updates = Collector(phone.transport.events())
        try await phone.manager.connect(phone.central.peripheralIDs[0])
        #expect(phone.manager.boards[phone.id]?.hasAckedDelivery == true)
        #expect(phone.manager.boards[phone.id]?.hello?.streamID == 0x5EED_1234)
        // First contact: the stream is saved right away, with no loss counted.
        #expect(streams.load(phone.id)?.streamID == 0x5EED_1234 && phone.counters.lostRecords == 0)
        try await phone.manager.startSurvey(SurveyCapture())
        let started = ContinuousClock.now
        await phone.advance(byMs: 4_000, pause: .milliseconds(25))
        let elapsed = ContinuousClock.now - started
        #expect(await eventually { phone.counters.records > 100 })
        let acks = phone.central.receivedAcks(phone.id)
        #expect(acks.count >= 3)
        // At most one per 100 ms of real time, plus the first one.
        #expect(Double(acks.count) <= elapsed / .milliseconds(100) + 2, "\(acks.count) acks in \(elapsed)")
        #expect(zip(acks, acks.dropFirst()).allSatisfy { $0 < $1 })
        let stored = try #require(phone.central.storedRecords(phone.id))
        #expect(stored.first > 1)  // Acked records left the board.
        // No frame-gap counting, and the stream position is saved.
        #expect(phone.counters.missedNotifications == 0 && phone.counters.lostRecords == 0)
        #expect(streams.load(phone.id).map { $0.through > 0 && $0.streamID == 0x5EED_1234 } == true)
        #expect(updates.values.contains { if case .recordStream = $0 { true } else { false } })
        phone.central.shutdown()
    }

    @Test("A dropout loses nothing: the backlog arrives after the reconnect, without duplicates")
    func dropoutResumes() async throws {
        let phone = phone()
        phone.central.setBacklogRate(1, on: phone.id)
        try await phone.manager.connect(phone.central.peripheralIDs[0])
        try await phone.manager.startSurvey(SurveyCapture())
        await phone.advance(byMs: 2_000)
        phone.central.injectLinkLoss(phone.id, outOfRange: true)
        await phone.advance(byMs: 4_000)  // The board keeps surveying and storing.
        phone.central.setInRange(true, phone.id)
        #expect(await eventually { phone.manager.boards[phone.id]?.isReady == true })
        await phone.advance(byMs: 3_000)
        let backlog = phone.manager.boards[phone.id]?.status?.backlogBytes ?? 0
        #expect(backlog > 0, "catch-up still running, so live and backlog interleave")
        await stopAndDrain(phone)
        let stored = try #require(phone.central.storedRecords(phone.id))
        #expect(phone.through == stored.next - 1)
        // Every rseq from 1 arrived exactly once and nothing was lost.
        #expect(phone.counters.records == Int(phone.through))
        #expect(phone.counters.lostRecords == 0 && phone.counters.recordsLost == 0)
        #expect(phone.manager.boards[phone.id]?.hello?.resumeRseq ?? 0 > 1)
        // After the final ack the board holds nothing.
        #expect(await eventually { phone.central.storedRecords(phone.id).map { $0.first == $0.next } == true })
        phone.central.shutdown()
    }

    @Test("A second dropout during catch-up: live records sent ahead come again and are dropped")
    func dropoutDuringCatchUp() async throws {
        let phone = phone()
        phone.central.setBacklogRate(1, on: phone.id)
        try await phone.manager.connect(phone.central.peripheralIDs[0])
        try await phone.manager.startSurvey(SurveyCapture())
        await phone.advance(byMs: 1_000)
        for _ in 0..<2 {
            phone.central.injectLinkLoss(phone.id, outOfRange: true)
            await phone.advance(byMs: 4_000)
            phone.central.setInRange(true, phone.id)
            #expect(await eventually { phone.manager.boards[phone.id]?.isReady == true })
            await phone.advance(byMs: 1_500)
        }
        await stopAndDrain(phone)
        #expect(phone.counters.duplicateRecords > 0)
        #expect(phone.counters.records == Int(phone.through) && phone.counters.lostRecords == 0)
        phone.central.shutdown()
    }

    @Test("Records the full ring overwrote are counted exactly, and only once")
    func exactLoss() async throws {
        let phone = phone(capacity: 150)
        let events = Collector(phone.manager.events())
        try await phone.manager.connect(phone.central.peripheralIDs[0])
        try await phone.manager.startSurvey(SurveyCapture())
        await phone.advance(byMs: 1_000)
        phone.central.injectLinkLoss(phone.id, outOfRange: true)
        await phone.advance(byMs: 8_000)  // Far more than 150 records.
        phone.central.setInRange(true, phone.id)
        #expect(await eventually { phone.manager.boards[phone.id]?.isReady == true })
        await phone.advance(byMs: 1_000)
        await stopAndDrain(phone)
        let lost = phone.counters.lostRecords
        #expect(lost > 0)
        #expect(phone.counters.records + lost == Int(phone.through))
        // The board's dropped_records also counts these; with acked delivery it is not added again.
        #expect(phone.manager.boards[phone.id]?.status?.droppedRecords ?? 0 > 0)
        #expect(phone.counters.droppedRecords == 0 && phone.counters.recordsLost == lost)
        let reported = events.values.reduce(0) { if case .recordsLost(_, let records, false) = $1 { $0 + records } else { $0 } }
        #expect(reported == lost)
        phone.central.shutdown()
    }

    @Test("After an app relaunch the phone resumes from its saved position")
    func resumeAfterRelaunch() async throws {
        let first = phone()
        try await first.manager.connect(first.central.peripheralIDs[0])
        try await first.manager.startSurvey(SurveyCapture())
        await first.advance(byMs: 2_000)
        let saved = try #require(streams.load(first.id))
        #expect(saved.through > 0)
        // The app dies while the board keeps surveying; a new launch has only the stores.
        let central = SimulatedBLECentral(boardCount: 1, seed: 21, pairedWithPhone: [0])
        central.adoptBoard(first.id, from: first.central)
        first.central.shutdown()
        central.advance(byMs: 2_000)
        let second = phone(central, acked: false)  // Adopted with its record stream.
        #expect(await second.transport.recordStreamPosition(for: second.id) == saved)
        try await second.manager.connect(second.id)
        let hello = try #require(second.manager.boards[second.id]?.hello)
        #expect(hello.recordsAck && hello.streamID == saved.streamID)
        // The board resumes at the phone's point, or at what it still holds if it freed more.
        #expect(hello.resumeRseq == max(saved.through + 1, hello.firstAvailableRseq))
        // What arrived before the survey started comes again for it.
        try await second.manager.startSurvey(SurveyCapture())
        await second.advance(byMs: 2_000)
        await stopAndDrain(second)
        #expect(second.counters.streamRestarts == 0 && second.counters.lostRecords == 0)
        #expect(second.counters.records == Int(second.through) - Int(hello.resumeRseq) + 1)
        central.shutdown()
    }

    @Test("A board restart is reported as a loss of unknown size and counting starts over")
    func restart() async throws {
        let phone = phone()
        let events = Collector(phone.manager.events())
        try await phone.manager.connect(phone.central.peripheralIDs[0])
        try await phone.manager.startSurvey(SurveyCapture())
        await phone.advance(byMs: 1_500)
        phone.central.restartRecordStream(on: phone.id, streamID: 0x0BAD_CAFE)
        #expect(await eventually { phone.manager.boards[phone.id]?.hello?.streamID == 0x0BAD_CAFE })
        #expect(await eventually { phone.counters.streamRestarts == 1 })
        #expect(events.values.contains { if case .recordsLost(_, _, boardRestarted: true) = $0 { true } else { false } })
        #expect(streams.load(phone.id)?.streamID == 0x0BAD_CAFE)
        phone.central.shutdown()
    }

    @Test("A 1.0 board gets a 1.0 connection: no acks, frame gaps counted as before")
    func protocolOneFallback() async throws {
        let phone = phone(acked: false)
        let transportEvents = Collector(phone.transport.events())
        try await phone.manager.connect(phone.central.peripheralIDs[0])
        let hello = try #require(phone.manager.boards[phone.id]?.hello)
        #expect(!hello.recordsAck && hello.streamID == 0)
        #expect(phone.manager.boards[phone.id]?.hasAckedDelivery == false)
        try await phone.manager.startSurvey(SurveyCapture())
        await phone.advance(byMs: 1_000)
        phone.central.injectLostNotifications(3, on: phone.id)
        await phone.advance(byMs: 2_000)
        #expect(await eventually { phone.counters.missedNotifications == 3 })
        #expect(phone.counters.recordsLost == 3)
        #expect(!transportEvents.values.contains { if case .recordStream = $0 { true } else { false } })
        #expect(streams.load(phone.id) == nil)
        await phone.manager.stopSurvey()
        phone.central.shutdown()
    }

    /// A 1.1 board whose record ring is not in PSRAM (C3, C6, S3 without it)
    /// answers HelloResult.records_ack false although the phone asked
    /// (protocol.md section 8, "Turning it on"). The simulated board without
    /// a record stream answers the same way.
    @Test("A 1.1 board that declines acked delivery works as a 1.0 board through a dropout and Stop")
    func declinedByBoard() async throws {
        let phone = phone(acked: false)
        let transportEvents = Collector(phone.transport.events())
        try await phone.manager.connect(phone.central.peripheralIDs[0])
        #expect(phone.manager.boards[phone.id]?.info?.protocolMinor == UInt32(NSBProtocolVersion.minor.rawValue))
        #expect(phone.manager.boards[phone.id]?.hello?.recordsAck == false)
        try await phone.manager.startSurvey(SurveyCapture())
        await phone.advance(byMs: 1_000)
        phone.central.injectLinkLoss(phone.id, outOfRange: true)
        await phone.advance(byMs: 1_000)
        phone.central.setInRange(true, phone.id)
        #expect(await eventually { phone.manager.boards[phone.id]?.isReady == true })
        #expect(phone.manager.boards[phone.id]?.hello?.recordsAck == false)
        #expect(phone.manager.boards[phone.id]?.hasAckedDelivery == false)
        #expect(phone.manager.boards[phone.id]?.recordStream == nil)
        // Stop does not wait for stored records (the drain stall limit is 5 s): the board keeps none.
        let stopping = ContinuousClock.now
        await phone.manager.stopSurvey()
        #expect(ContinuousClock.now - stopping < .seconds(3))
        #expect(phone.manager.drain == nil)
        #expect(!transportEvents.values.contains { if case .recordStream = $0 { true } else { false } })
        #expect(streams.load(phone.id) == nil)
        phone.central.shutdown()
    }

    @Test("With no survey running nothing is acked; the next survey gets the board's records")
    func noSurveyNoAcks() async throws {
        let phone = phone()
        phone.central.setBacklogRate(1, on: phone.id)
        try await phone.manager.connect(phone.central.peripheralIDs[0])
        try await phone.manager.startSurvey(SurveyCapture())
        await phone.advance(byMs: 1_000)
        phone.central.injectLinkLoss(phone.id, outOfRange: true)
        await phone.advance(byMs: 3_000)  // The board keeps surveying and storing.
        await phone.manager.stopSurvey()  // Out of range: nothing to drain.
        let first = phone.counters.records
        let through = phone.through
        phone.central.setInRange(true, phone.id)
        #expect(await eventually { phone.manager.boards[phone.id]?.isReady == true })
        await phone.advance(byMs: 3_000)
        // The phone stops a board that kept surveying for a survey that has ended.
        #expect(phone.manager.boards[phone.id]?.status?.state == .idle)
        #expect(await eventually { phone.manager.boards[phone.id]?.recordStream?.withheldRecords ?? 0 > 0 })
        #expect(phone.counters.records == first && phone.through == through)
        #expect(phone.central.receivedAcks(phone.id).allSatisfy { $0 <= through })
        let held = try #require(phone.central.storedRecords(phone.id))
        #expect(held.first <= through + 1 && held.next > through + 1)
        // The next survey asks for them again and stores them.
        try await phone.manager.startSurvey(SurveyCapture())
        await phone.advance(byMs: 2_000)
        await stopAndDrain(phone)
        #expect(first + phone.counters.records == Int(phone.through))
        #expect(phone.counters.lostRecords == 0 && phone.counters.discardedRecords == 0)
        #expect(phone.through >= held.next - 1)
        phone.central.shutdown()
    }

    @Test("With no survey running, the user can discard what the board holds: freed, counted as discarded")
    func discardHeld() async throws {
        let phone = phone()
        phone.central.setBacklogRate(1, on: phone.id)
        try await phone.manager.connect(phone.central.peripheralIDs[0])
        try await phone.manager.startSurvey(SurveyCapture())
        await phone.advance(byMs: 1_000)
        phone.central.injectLinkLoss(phone.id, outOfRange: true)
        await phone.advance(byMs: 3_000)
        await phone.manager.stopSurvey()
        phone.central.setInRange(true, phone.id)
        #expect(await eventually { phone.manager.boards[phone.id]?.isReady == true })
        await phone.advance(byMs: 2_000)
        #expect(phone.manager.boards[phone.id]?.recordStream?.withheldRecords ?? 0 > 0)
        let discarded = await phone.manager.discardStoredRecords(phone.id)
        #expect(discarded > 0)
        // The counters follow the transport's stream event, which another task delivers.
        #expect(await eventually { phone.counters.discardedRecords == discarded && phone.counters.recordsLost == 0 })
        #expect(await eventually { phone.central.storedRecords(phone.id).map { $0.first == $0.next } == true })
        #expect(await eventually { phone.manager.boards[phone.id]?.recordStream?.withheldRecords == 0 })
        phone.central.shutdown()
    }

    @Test("Skip while draining discards the rest on purpose: acked through next_rseq - 1, not lost")
    func skipDrain() async throws {
        let phone = phone()
        phone.central.setBacklogRate(1, on: phone.id)
        try await phone.manager.connect(phone.central.peripheralIDs[0])
        try await phone.manager.startSurvey(SurveyCapture())
        await phone.advance(byMs: 1_000)
        phone.central.injectLinkLoss(phone.id, outOfRange: true)
        await phone.advance(byMs: 6_000)
        phone.central.setInRange(true, phone.id)
        #expect(await eventually { phone.manager.boards[phone.id]?.isReady == true })
        await phone.advance(byMs: 1_000)
        let stopping = Task { await phone.manager.stopSurvey() }
        #expect(await eventually { phone.manager.drain != nil })
        #expect(phone.manager.drain?.bytesLeft ?? 0 > 0)
        phone.manager.skipDrain()
        await stopping.value
        #expect(phone.manager.drain == nil)
        // The counters follow the transport's stream event, which another task delivers.
        #expect(await eventually { phone.counters.discardedRecords > 0 })
        let discarded = phone.counters.discardedRecords
        #expect(discarded > 0 && phone.counters.lostRecords == 0 && phone.counters.recordsLost == 0)
        #expect(phone.counters.records + discarded == Int(phone.through))
        // The ack frees everything the board stored, sent or not.
        #expect(await eventually { phone.central.storedRecords(phone.id).map { $0.first == $0.next } == true })
        let stored = try #require(phone.central.storedRecords(phone.id))
        #expect(phone.central.receivedAcks(phone.id).last == stored.next - 1)
        phone.central.shutdown()
    }

    @Test("A stalled drain ends without acking the rest, which stays on the board")
    func stalledDrain() async throws {
        let phone = phone(drainStallLimit: .seconds(1))
        phone.central.setBacklogRate(1, on: phone.id)
        try await phone.manager.connect(phone.central.peripheralIDs[0])
        try await phone.manager.startSurvey(SurveyCapture())
        await phone.advance(byMs: 1_000)
        phone.central.injectLinkLoss(phone.id, outOfRange: true)
        await phone.advance(byMs: 4_000)
        phone.central.setInRange(true, phone.id)
        #expect(await eventually { phone.manager.boards[phone.id]?.isReady == true })
        await phone.advance(byMs: 300)
        phone.central.setBacklogRate(0, on: phone.id)  // The backlog stops moving.
        let started = ContinuousClock.now
        let stopping = Task { await phone.manager.stopSurvey() }
        let clock = Task {
            while !Task.isCancelled {
                phone.central.advance(byMs: 100)
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        await stopping.value
        clock.cancel()
        #expect(ContinuousClock.now - started < .seconds(10))
        #expect(phone.manager.drain == nil && phone.manager.boards[phone.id]?.recordStream?.drained == false)
        let stored = try #require(phone.central.storedRecords(phone.id))
        #expect(stored.next - 1 > phone.through && stored.first <= phone.through + 1)
        #expect(phone.central.receivedAcks(phone.id).allSatisfy { $0 <= phone.through })
        #expect(phone.counters.discardedRecords == 0 && phone.counters.lostRecords == 0)
        phone.central.shutdown()
    }

    /// Stop, then let simulated time run while `stopSurvey` waits for the drain.
    private func stopAndDrain(_ phone: Phone) async {
        let stopping = Task { await phone.manager.stopSurvey() }
        let clock = Task {
            while !Task.isCancelled {
                phone.central.advance(byMs: 100)
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        await stopping.value
        clock.cancel()
        #expect(phone.manager.boards[phone.id]?.recordStream?.drained == true)
    }
}
