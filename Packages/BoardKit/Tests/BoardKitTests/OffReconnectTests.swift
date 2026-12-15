import BoardProtocol
import Foundation
import Testing
@testable import BoardKit

/// A board that reports `BoardStatus.state` OFF before it turns itself off
/// (protocol.md, BoardStatus `state`): the phone stops retrying and waits for
/// it to advertise again, and an OFF board never holds up the drain after Stop.
@Suite("Board turned off", .timeLimit(.minutes(1)))
@MainActor
struct OffReconnectTests {
    let known = InMemoryKnownBoardStore()
    let streams = InMemoryRecordStreamStore()

    /// A policy whose attempts time out quickly, so a board that is retried
    /// shows failed attempts within the test.
    static let retrying = ReconnectPolicy(
        initialDelay: .milliseconds(10), multiplier: 2, maxDelay: .milliseconds(80), attemptTimeout: .milliseconds(150)
    )

    func phone(acked: Bool = false, drainStallLimit: Duration = .seconds(30)) -> (SimulatedBLECentral, BLEBoardTransport, BoardManager) {
        let central = SimulatedBLECentral(boardCount: 2, seed: 31)
        if acked { central.enableAckedDelivery(on: central.boardIDs[0]) }
        let transport = BLEBoardTransport(central: central, store: known, streamStore: streams, timing: AckedDeliveryTests.timing)
        let manager = BoardManager(
            transport: transport, appVersion: "test", reconnectPolicy: Self.retrying, resplitGrace: .seconds(20),
            drainStallLimit: drainStallLimit
        )
        return (central, transport, manager)
    }

    func advance(_ central: SimulatedBLECentral, byMs ms: UInt64) async {
        var remaining = ms
        while remaining > 0 {
            central.advance(byMs: min(remaining, 100))
            remaining -= min(remaining, 100)
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("OFF: no retries and no reconnecting state; the board rejoins the survey when it advertises again")
    func offThenOn() async throws {
        let (central, _, manager) = phone()
        let events = Collector(manager.events())
        let ids = central.boardIDs
        for peripheral in central.peripheralIDs { try await manager.connect(peripheral) }
        try await manager.startSurvey(SurveyCapture())
        await advance(central, byMs: 1_000)
        let before = manager.boards[ids[1]]?.assignment
        central.turnOff(ids[0])
        #expect(await eventually { manager.boards[ids[0]]?.connection.isConnected == false })
        #expect(manager.boards[ids[0]]?.turnedOff == true)
        // The other board takes its channels now, not after the 20 s grace for a dropped board.
        #expect(await eventually { manager.boards[ids[1]]?.assignment.map { $0 != before } == true })
        try? await Task.sleep(for: .seconds(1))  // Several attempt timeouts.
        #expect(!events.values.contains { if case .reconnectAttemptFailed(ids[0], _, _) = $0 { true } else { false } })
        #expect(manager.boards[ids[0]]?.reconnect == nil)
        // Turned on: it advertises, the waiting connect completes and it goes back to work.
        central.turnOn(ids[0])
        #expect(await eventually { manager.boards[ids[0]]?.isReady == true })
        #expect(manager.boards[ids[0]]?.turnedOff == false)
        #expect(await eventually { manager.boards[ids[0]]?.assignment != nil })
        #expect(events.values.contains { if case .linkGapEnded(ids[0], _, true) = $0 { true } else { false } })
        await manager.stopSurvey()
        central.shutdown()
    }

    @Test("A link loss without OFF is still retried")
    func plainLossRetries() async throws {
        let (central, _, manager) = phone()
        let events = Collector(manager.events())
        let id = central.boardIDs[0]
        try await manager.connect(central.peripheralIDs[0])
        central.injectLinkLoss(id, outOfRange: true)
        #expect(await eventually { events.values.contains { if case .reconnectAttemptFailed(id, _, _) = $0 { true } else { false } } })
        #expect(manager.boards[id]?.turnedOff == false)
        central.shutdown()
    }

    @Test("A reconnect that gets no answer marks the board unreachable after the policy's time, and a reconnect clears it")
    func unreachableAfterAWhile() async throws {
        let central = SimulatedBLECentral(boardCount: 1, seed: 32)
        let transport = BLEBoardTransport(central: central, store: known, streamStore: streams, timing: AckedDeliveryTests.timing)
        // A pending connect, as in the app: one attempt that never times out.
        let manager = BoardManager(
            transport: transport, appVersion: "test",
            reconnectPolicy: ReconnectPolicy(initialDelay: .milliseconds(10), maxDelay: .milliseconds(80), unreachableAfter: .milliseconds(300))
        )
        let id = central.boardIDs[0]
        try await manager.connect(central.peripheralIDs[0])
        central.injectLinkLoss(id, outOfRange: true)
        #expect(await eventually { manager.boards[id]?.reconnect != nil })
        #expect(manager.boards[id]?.reconnect?.unreachable == false)
        #expect(await eventually { manager.boards[id]?.reconnect?.unreachable == true })
        #expect(manager.boards[id]?.reconnect?.attempt == 1)
        central.setInRange(true, id)
        #expect(await eventually { manager.boards[id]?.isReady == true })
        #expect(manager.boards[id]?.reconnect == nil)
        // The next dropout starts counting again.
        central.injectLinkLoss(id, outOfRange: true)
        #expect(await eventually { manager.boards[id]?.reconnect != nil })
        #expect(manager.boards[id]?.reconnect?.unreachable == false)
        central.shutdown()
    }

    @Test("A board that turns off during the drain after Stop ends it at once, without acking the rest")
    func offDuringDrain() async throws {
        let (central, _, manager) = phone(acked: true, drainStallLimit: .seconds(30))
        let id = central.boardIDs[0]
        central.setBacklogRate(1, on: id)
        try await manager.connect(central.peripheralIDs[0])
        try await manager.startSurvey(SurveyCapture())
        await advance(central, byMs: 1_000)
        central.injectLinkLoss(id, outOfRange: true)
        await advance(central, byMs: 4_000)
        central.setInRange(true, id)
        #expect(await eventually { manager.boards[id]?.isReady == true })
        await advance(central, byMs: 500)
        let started = ContinuousClock.now
        let stopping = Task { await manager.stopSurvey() }
        #expect(await eventually { manager.drain != nil })
        let through = manager.boards[id]?.recordStream?.position.through ?? 0
        #expect(manager.boards[id]?.recordStream?.drained != true)
        central.turnOff(id)
        await stopping.value
        // Well before the 30 s stall limit.
        #expect(ContinuousClock.now - started < .seconds(10))
        #expect(manager.drain == nil && manager.boards[id]?.turnedOff == true)
        #expect(central.receivedAcks(id).allSatisfy { $0 <= through })
        #expect(manager.counters(for: id).discardedRecords == 0)
        central.shutdown()
    }
}
