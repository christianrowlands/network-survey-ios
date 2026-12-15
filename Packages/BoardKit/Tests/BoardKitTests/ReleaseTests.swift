import BoardProtocol
import Foundation
import Testing
@testable import BoardKit

/// Letting go of idle boards while the app is in the background, and
/// connecting them again when it comes back (`releaseIdleBoards`,
/// `reclaimReleasedBoards`).
@Suite("Releasing idle boards", .timeLimit(.minutes(1)))
@MainActor
struct ReleaseTests {
    let known = InMemoryKnownBoardStore()

    func phone(boards: Int = 1) -> (SimulatedBLECentral, BoardManager) {
        let central = SimulatedBLECentral(boardCount: boards, seed: 41)
        let transport = BLEBoardTransport(central: central, store: known, timing: AckedDeliveryTests.timing)
        let manager = BoardManager(
            transport: transport, appVersion: "test", reconnectPolicy: BoardManagerTests.fastReconnect, resplitGrace: .milliseconds(50)
        )
        return (central, manager)
    }

    @Test("An idle board is disconnected and not retried, then connected again")
    func releaseAndReclaim() async throws {
        let (central, manager) = phone()
        let id = central.boardIDs[0]
        try await manager.connect(central.peripheralIDs[0])
        #expect(await manager.releaseIdleBoards() == [id])
        #expect(await eventually { !central.isConnected(id) })
        #expect(manager.boards[id]?.isReady == false && manager.boards[id]?.reconnect == nil)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!central.isConnected(id))  // No reconnect while released.
        manager.reclaimReleasedBoards()
        #expect(await eventually { manager.boards[id]?.isReady == true })
        // Nothing left to reclaim.
        manager.reclaimReleasedBoards()
        #expect(manager.boards[id]?.reconnect == nil)
        central.shutdown()
    }

    @Test("Nothing is released while a survey runs, and kept boards stay")
    func surveyAndKept() async throws {
        let (central, manager) = phone(boards: 2)
        let ids = central.boardIDs
        for peripheral in central.peripheralIDs { try await manager.connect(peripheral) }
        try await manager.startSurvey(SurveyCapture())
        #expect(await manager.releaseIdleBoards() == [])
        #expect(manager.boards[ids[0]]?.isReady == true && manager.boards[ids[1]]?.isReady == true)
        await manager.stopSurvey()
        #expect(await manager.releaseIdleBoards(keeping: [ids[1]]) == [ids[0]])
        #expect(manager.boards[ids[1]]?.isReady == true)
        manager.reclaimReleasedBoards()
        #expect(await eventually { manager.boards[ids[0]]?.isReady == true })
        central.shutdown()
    }

    @Test("A board out of range stops being waited for, and is waited for again after the reclaim")
    func outOfRange() async throws {
        let (central, manager) = phone()
        let id = central.boardIDs[0]
        try await manager.connect(central.peripheralIDs[0])
        central.injectLinkLoss(id, outOfRange: true)
        #expect(await eventually { manager.boards[id]?.reconnect != nil })
        #expect(await manager.releaseIdleBoards() == [id])
        #expect(manager.boards[id]?.reconnect == nil)
        manager.reclaimReleasedBoards()
        #expect(await eventually { manager.boards[id]?.reconnect != nil })
        central.setInRange(true, id)
        #expect(await eventually { manager.boards[id]?.isReady == true })
        central.shutdown()
    }

    @Test("A board that turned itself off stays turned off and connects once it is on")
    func turnedOff() async throws {
        let (central, manager) = phone()
        let id = central.boardIDs[0]
        try await manager.connect(central.peripheralIDs[0])
        central.turnOff(id)
        #expect(await eventually { manager.boards[id]?.turnedOff == true && manager.boards[id]?.connection.isConnected == false })
        #expect(await manager.releaseIdleBoards() == [id])
        manager.reclaimReleasedBoards()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(manager.boards[id]?.turnedOff == true && manager.boards[id]?.reconnect == nil)
        central.turnOn(id)
        #expect(await eventually { manager.boards[id]?.isReady == true })
        central.shutdown()
    }

    @Test("A board removed while released is not connected again")
    func removedMeanwhile() async throws {
        let (central, manager) = phone()
        let id = central.boardIDs[0]
        try await manager.connect(central.peripheralIDs[0])
        await manager.releaseIdleBoards()
        await manager.forget(id)
        manager.reclaimReleasedBoards()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(manager.boards[id] == nil && !central.isConnected(id))
        central.shutdown()
    }
}
