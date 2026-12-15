import BoardKit
import Foundation
import UserNotifications

/// Low battery warnings for the Scouts in a running survey: one when a Scout
/// reaches 20 % and one at 10 %, each at most once per Scout per survey. The
/// charge is the fuel gauge's when the Scout has one, else the estimate from
/// its cell voltage (`BoardBattery.percent`). A Scout on USB power without a
/// battery reports none and is never warned about.
struct ScoutBatteryAlerts {
    static let thresholds = [20, 10]

    struct Alert: Equatable {
        let board: BoardID
        /// The threshold reached, 20 or 10.
        let threshold: Int
        let percent: Int
    }

    private var missionID: String?
    /// The lowest threshold each Scout was warned about in this survey.
    private var warned: [BoardID: Int] = [:]

    /// The warning due for this reading, if any. A new `missionID` starts a
    /// new survey; nil (no survey) forgets the last one. A Scout first seen
    /// below both thresholds gets the 10 % warning only.
    mutating func check(missionID: String?, board: BoardID, percent: Int?) -> Alert? {
        guard let missionID else {
            self.missionID = nil
            warned = [:]
            return nil
        }
        if missionID != self.missionID {
            self.missionID = missionID
            warned = [:]
        }
        guard let percent, let reached = Self.thresholds.filter({ percent <= $0 }).min(),
              reached < warned[board] ?? Int.max
        else { return nil }
        warned[board] = reached
        return Alert(board: board, threshold: reached, percent: percent)
    }

    /// No survey runs: the next one starts afresh.
    mutating func reset() {
        missionID = nil
        warned = [:]
    }

    static func title(name: String) -> String {
        "\(name) battery low"
    }

    static func message(_ alert: Alert, name: String) -> String {
        alert.threshold <= 10
            ? "\(name) is at \(alert.percent)% and will soon run out. Plug it into USB power to keep surveying."
            : "\(name) is at \(alert.percent)%. Plug it into USB power soon to keep surveying."
    }
}

extension ScoutBatteryAlerts {
    /// Posts the warning as a notification, for an app in the background
    /// (the Survey screen shows it in the foreground). Only when the user
    /// already allowed notifications: a survey never asks.
    static func notify(_ alert: Alert, name: String) async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }
        let content = UNMutableNotificationContent()
        content.title = title(name: name)
        content.body = message(alert, name: name)
        content.sound = .default
        content.threadIdentifier = "scoutBattery"
        // One per Scout: the 10 % warning replaces the 20 % one.
        let request = UNNotificationRequest(identifier: "scoutBattery.\(alert.board.description)", content: content, trigger: nil)
        try? await center.add(request)
    }
}
