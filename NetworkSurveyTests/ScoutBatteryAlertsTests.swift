import BoardKit
import Foundation
import Testing
@testable import NetworkSurvey

@MainActor
@Suite("Scout low battery warnings")
struct ScoutBatteryAlertsTests {
    let board = BoardID(UUID())
    let other = BoardID(UUID())

    @Test("One warning at 20 % and one at 10 %, each once per survey")
    func oncePerThreshold() {
        var alerts = ScoutBatteryAlerts()
        #expect(alerts.check(missionID: "A", board: board, percent: 45) == nil)
        #expect(alerts.check(missionID: "A", board: board, percent: 20)?.threshold == 20)
        // A voltage estimate wobbles around the threshold: no repeat.
        #expect(alerts.check(missionID: "A", board: board, percent: 21) == nil)
        #expect(alerts.check(missionID: "A", board: board, percent: 19) == nil)
        #expect(alerts.check(missionID: "A", board: board, percent: 10) == .init(board: board, threshold: 10, percent: 10))
        #expect(alerts.check(missionID: "A", board: board, percent: 8) == nil)
        // Each Scout is warned on its own.
        #expect(alerts.check(missionID: "A", board: other, percent: 15)?.threshold == 20)
    }

    @Test("A Scout first seen below 10 % gets the 10 % warning only")
    func startsLow() {
        var alerts = ScoutBatteryAlerts()
        #expect(alerts.check(missionID: "A", board: board, percent: 7)?.threshold == 10)
        #expect(alerts.check(missionID: "A", board: board, percent: 18) == nil)
    }

    @Test("A new survey warns again; no battery or no survey never warns")
    func perSurvey() {
        var alerts = ScoutBatteryAlerts()
        #expect(alerts.check(missionID: "A", board: board, percent: 12)?.threshold == 20)
        #expect(alerts.check(missionID: "B", board: board, percent: 12)?.threshold == 20)
        #expect(alerts.check(missionID: "B", board: board, percent: nil) == nil)  // USB powered, no battery.
        #expect(alerts.check(missionID: nil, board: board, percent: 5) == nil)
        #expect(alerts.check(missionID: "B", board: board, percent: 12)?.threshold == 20)
        alerts.reset()
        #expect(alerts.check(missionID: "B", board: board, percent: 12)?.threshold == 20)
    }

    @Test("Messages")
    func messages() {
        #expect(ScoutBatteryAlerts.title(name: "NS-91AA") == "NS-91AA battery low")
        #expect(ScoutBatteryAlerts.message(.init(board: board, threshold: 20, percent: 18), name: "NS-91AA")
            == "NS-91AA is at 18%. Plug it into USB power soon to keep surveying.")
        #expect(ScoutBatteryAlerts.message(.init(board: board, threshold: 10, percent: 9), name: "NS-91AA")
            == "NS-91AA is at 9% and will soon run out. Plug it into USB power to keep surveying.")
    }
}
