import BoardProtocol
import Foundation

extension BoardManager {
    // MARK: - Consuming records (protocol 1.1)

    /// A survey consumes records from now on. Boards that withheld records
    /// while none did (protocol.md section 8, "No survey, no acks") get Hello
    /// again on their connection, which makes them send everything they still
    /// hold from the phone's resume point, so this survey stores those records
    /// with their original times.
    func beginConsumingRecords() async {
        for id in await transport.setRecordsConsumed(true) where boards[id]?.isReady == true {
            do {
                try await repeatHello(id)
            } catch {
                Self.log.notice("board \(id.description, privacy: .public) kept its stored records: Hello failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// With no survey running, a board with acked delivery is stopped once it
    /// is ready: it may still be surveying for a survey that ended while it
    /// was out of range. What it stored stays on it for the next survey, or
    /// goes to the stopped survey if that one is still draining.
    func stopIfNoSurvey(_ id: BoardID) async {
        guard capture == nil, boards[id]?.isReady == true, boards[id]?.hasAckedDelivery == true else { return }
        guard (try? await stop(id)) != nil, capture == nil else { return }
        if drain != nil {
            boards[id]?.recordStream?.drained = false
            drainBoards.insert(id)
        }
    }

    /// With no survey running: discards the records a board holds that no
    /// survey has stored (protocol.md section 8, "No survey running"), as a
    /// user choice. Counted as discarded. Returns how many.
    @discardableResult
    public func discardStoredRecords(_ id: BoardID) async -> Int {
        guard capture == nil, drain == nil, boards[id]?.hasAckedDelivery == true else { return 0 }
        return await transport.discardUnsentRecords(for: id)
    }

    // MARK: - Drain after Stop

    /// Stops waiting for the stopped boards and discards what they still hold
    /// (Skip). The discarded records are counted as discarded, not lost.
    public func skipDrain() {
        drain?.skipping = true
    }

    /// Waits until every stopped board with acked delivery is idle and has
    /// sent everything it stored (its last ack then goes out right away),
    /// while `drain` reports the progress. There is no time limit: it ends
    /// early only when the user skips (`skipDrain`, which acknowledges the
    /// rest so the board frees it) or when nothing moves for
    /// `drainStallLimit`, which leaves the rest unacknowledged on the board
    /// for the next survey. A board that disconnects or turns itself off
    /// leaves the drain the same way.
    func drainStoppedBoards(_ ids: Set<BoardID>) async {
        guard !ids.isEmpty else { return }
        drainBoards = ids
        drain = SurveyDrain(boards: ids.count, bytesLeft: bytesLeft(ids))
        defer {
            drainBoards = []
            drain = nil
        }
        var mark = DrainMark(self, ids)
        var lastProgress = ContinuousClock.now
        while true {
            let pending = drainBoards.filter(isDraining)
            if pending.isEmpty { return }
            if drain?.skipping == true {
                for id in pending {
                    let discarded = await transport.discardUnsentRecords(for: id)
                    Self.log.notice("board \(id.description, privacy: .public): skipped \(discarded, privacy: .public) stored records")
                }
                return
            }
            let now = ContinuousClock.now
            let current = DrainMark(self, pending)
            if current != mark {
                mark = current
                lastProgress = now
            } else if now - lastProgress >= drainStallLimit {
                Self.log.notice("drain stalled: \(pending.count, privacy: .public) boards keep their stored records for the next survey")
                return
            }
            drain = SurveyDrain(boards: pending.count, bytesLeft: bytesLeft(pending), skipping: drain?.skipping ?? false)
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// A board that turns itself off leaves the drain at once, like a stall:
    /// nothing more comes from it, and what it still holds is not acknowledged.
    private func isDraining(_ id: BoardID) -> Bool {
        boards[id]?.hasAckedDelivery == true && boards[id]?.recordStream?.drained != true && boards[id]?.turnedOff != true
    }

    private func bytesLeft(_ ids: Set<BoardID>) -> Int {
        ids.reduce(0) { $0 + Int(boards[$1]?.status?.backlogBytes ?? 0) }
    }

    /// What moves while a drain makes progress.
    private struct DrainMark: Equatable {
        var through: UInt64 = 0
        var received = 0
        var backlogBytes: UInt64 = 0
        var boards = 0

        @MainActor init(_ manager: BoardManager, _ ids: Set<BoardID>) {
            boards = ids.count
            for id in ids {
                let state = manager.boards[id]
                if let position = state?.recordStream?.position {
                    through += UInt64(position.through)
                    received += position.received.reduce(0) { $0 + $1.count }
                }
                backlogBytes += UInt64(state?.status?.backlogBytes ?? 0)
            }
        }
    }
}
