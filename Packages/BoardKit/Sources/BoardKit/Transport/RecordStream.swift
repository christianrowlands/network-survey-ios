import BoardProtocol
import Foundation

/// Where the phone stands in a board's record stream (protocol 1.1, acked
/// delivery, protocol.md section 8). Saved per board so a reconnect or an app
/// relaunch resumes where the phone left off.
public struct RecordStreamPosition: Codable, Equatable, Sendable {
    /// The board's record stream (one per boot). 0: none known.
    public var streamID: UInt32
    /// Every rseq of the stream up to this one has arrived or was counted lost.
    /// 0: nothing yet.
    public var through: UInt32
    /// rseqs above `through + 1` that already arrived (live records ahead of an
    /// unfinished backlog), sorted and disjoint. Lets the phone drop them when
    /// the board sends them again.
    public var received: [ClosedRange<UInt32>]

    public init(streamID: UInt32, through: UInt32, received: [ClosedRange<UInt32>] = []) {
        self.streamID = streamID
        self.through = through
        self.received = received
    }

    /// `Hello.resume_from_rseq`: the lowest rseq the phone still needs, 0 for everything.
    public var resumeFromRseq: UInt32 {
        streamID == 0 ? 0 : (through == .max ? .max : through + 1)
    }
}

/// What changed in a board's record stream, reported with `BoardEvent.recordStream`
/// after the HelloResult, Records or Status notification that changed it.
public struct RecordStreamUpdate: Equatable, Sendable {
    public var position: RecordStreamPosition
    /// Records found lost by this update: the board's ring overwrote them
    /// before they arrived. Exact.
    public var lostRecords: Int
    /// The board restarted (or began a new stream): what the phone had not
    /// received from the old stream is gone, and how much is unknown.
    public var restarted: Bool
    /// Records dropped as duplicates since the last update.
    public var duplicateRecords: Int
    /// `next_rseq` from the latest Status or HelloResult, 0 if unknown.
    public var boardNextRseq: UInt32
    /// The board is idle and every record it stored has arrived: after Stop,
    /// nothing is left to drain.
    public var drained: Bool
    /// Records that arrived on this connection while no survey consumed them,
    /// since its last Hello. They were neither passed on nor acknowledged, so
    /// the board still holds them; a Hello sent again makes it send them again.
    public var withheldRecords: Int
    /// Records the user chose to discard in this update (Skip while draining).
    /// Not a loss.
    public var discardedRecords: Int

    public init(
        position: RecordStreamPosition, lostRecords: Int = 0, restarted: Bool = false, duplicateRecords: Int = 0,
        boardNextRseq: UInt32 = 0, drained: Bool = false, withheldRecords: Int = 0, discardedRecords: Int = 0
    ) {
        self.position = position
        self.lostRecords = lostRecords
        self.restarted = restarted
        self.duplicateRecords = duplicateRecords
        self.boardNextRseq = boardNextRseq
        self.drained = drained
        self.withheldRecords = withheldRecords
        self.discardedRecords = discardedRecords
    }
}

/// The phone side of acked delivery for one board: which rseqs arrived, the
/// contiguous `through` to acknowledge, duplicates and exact losses
/// (protocol.md section 8, "Acked delivery and resume"). Feed it HelloResult,
/// Records and Status in the order they arrived.
struct RecordStreamTracker: Equatable, Sendable {
    private(set) var position: RecordStreamPosition
    private(set) var boardNextRseq: UInt32 = 0
    private(set) var boardIdle = false

    init(saved: RecordStreamPosition?) {
        position = saved ?? RecordStreamPosition(streamID: 0, through: 0)
    }

    var streamID: UInt32 { position.streamID }
    var through: UInt32 { position.through }

    /// Every stored record has arrived and the board is idle.
    var drained: Bool {
        boardIdle && boardNextRseq != 0 && UInt64(through) + 1 >= UInt64(boardNextRseq)
    }

    /// Applies a HelloResult that turned acked delivery on. A stream other
    /// than the saved one means the board restarted. With nothing saved (a
    /// board this phone never resumed from), records below
    /// `first_available_rseq` are not counted: the phone cannot know whether
    /// it ever needed them.
    mutating func begin(_ result: NSBHelloResult) -> (lost: Int, restarted: Bool) {
        var restarted = false
        if result.streamID != position.streamID {
            let hadStream = position.streamID != 0
            restarted = hadStream
            position = RecordStreamPosition(streamID: result.streamID, through: 0)
            if !hadStream, result.firstAvailableRseq > 1 {
                position.through = result.firstAvailableRseq - 1
            }
        }
        boardNextRseq = result.nextRseq
        boardIdle = false
        return (applyFirstAvailable(result.firstAvailableRseq), restarted)
    }

    /// Applies a Status from the acked connection.
    mutating func noteStatus(_ status: NSBBoardStatus) -> (lost: Int, restarted: Bool) {
        var restarted = false
        if status.streamID != 0, status.streamID != position.streamID {
            // A new stream mid-connection (the board ran out of rseqs).
            restarted = position.streamID != 0
            position = RecordStreamPosition(streamID: status.streamID, through: 0)
        }
        if status.nextRseq != 0 { boardNextRseq = status.nextRseq }
        boardIdle = status.state == .idle
        return (applyFirstAvailable(status.firstAvailableRseq), restarted)
    }

    /// Takes a batch of `count` records numbered from `firstRseq`. Returns the
    /// offsets of the records that are new; the rest are duplicates.
    mutating func accept(firstRseq: UInt32, count: Int) -> [Int] {
        guard firstRseq > 0, count > 0 else { return [] }
        let last = UInt32(min(UInt64(firstRseq) + UInt64(count) - 1, UInt64(UInt32.max)))
        var kept: [Int] = []
        kept.reserveCapacity(count)
        for offset in 0..<Int(last - firstRseq + 1) {
            let rseq = firstRseq + UInt32(offset)
            if rseq > position.through, !contains(rseq) { kept.append(offset) }
        }
        if last > position.through {
            insert(max(firstRseq, position.through + 1)...last)
            absorb()
        }
        return kept
    }

    /// How many of a batch's records are new, without taking them.
    func newCount(firstRseq: UInt32, count: Int) -> Int {
        guard firstRseq > 0, count > 0 else { return 0 }
        let last = UInt32(min(UInt64(firstRseq) + UInt64(count) - 1, UInt64(UInt32.max)))
        return (firstRseq...last).count(where: { $0 > position.through && !contains($0) })
    }

    /// Skip: gives up every record the board stored and the phone does not
    /// have, through `next_rseq - 1` of the latest Status. Returns how many
    /// that discards.
    mutating func discardUnsent() -> Int {
        applyFirstAvailable(boardNextRseq)
    }

    /// The loss rule: every rseq below `first` that has not arrived is gone.
    private mutating func applyFirstAvailable(_ first: UInt32) -> Int {
        guard first > 1, first - 1 > position.through else { return 0 }
        let gap = (position.through + 1)...(first - 1)
        var lost = gap.count
        for range in position.received where range.overlaps(gap) {
            lost -= range.clamped(to: gap).count
        }
        position.received = position.received.compactMap { range in
            range.upperBound < first ? nil : max(range.lowerBound, first)...range.upperBound
        }
        position.through = first - 1
        absorb()
        return lost
    }

    private func contains(_ rseq: UInt32) -> Bool {
        position.received.contains { $0.contains(rseq) }
    }

    /// Adds a range to the sorted, disjoint list, merging overlapping and
    /// adjacent ranges.
    private mutating func insert(_ new: ClosedRange<UInt32>) {
        var merged = new
        var result: [ClosedRange<UInt32>] = []
        var placed = false
        for range in position.received {
            if UInt64(range.upperBound) + 1 < UInt64(merged.lowerBound) {
                result.append(range)
            } else if UInt64(merged.upperBound) + 1 < UInt64(range.lowerBound) {
                if !placed {
                    result.append(merged)
                    placed = true
                }
                result.append(range)
            } else {
                merged = min(range.lowerBound, merged.lowerBound)...max(range.upperBound, merged.upperBound)
            }
        }
        if !placed { result.append(merged) }
        position.received = result
    }

    /// Moves `through` over ranges that now continue it.
    private mutating func absorb() {
        while let first = position.received.first, UInt64(first.lowerBound) <= UInt64(position.through) + 1 {
            position.through = max(position.through, first.upperBound)
            position.received.removeFirst()
        }
    }
}

/// When to send `AckRecords`: about once a second while `through` moves, and
/// right away once the board is drained after Stop or the user skipped the rest.
struct RecordAckSchedule: Sendable {
    var interval: Duration = .seconds(1)
    private(set) var acked: RecordStreamPosition?
    private(set) var lastSentAt: ContinuousClock.Instant?
    /// The next ack goes out without waiting for the interval.
    private(set) var urgent = false

    func isDue(_ position: RecordStreamPosition, drained: Bool, now: ContinuousClock.Instant) -> Bool {
        guard position.streamID != 0, position.through > 0 else { return false }
        if let acked, acked.streamID == position.streamID, acked.through >= position.through { return false }
        if drained || urgent { return true }
        guard let lastSentAt else { return true }
        return now - lastSentAt >= interval
    }

    mutating func expedite() {
        urgent = true
    }

    mutating func sent(_ position: RecordStreamPosition, at time: ContinuousClock.Instant) {
        acked = position
        lastSentAt = time
        urgent = false
    }

    /// An ack the board refused (for example an ATT error while its Control
    /// write slots are busy): the next one waits the usual interval.
    mutating func failed(at time: ContinuousClock.Instant) {
        lastSentAt = time
        urgent = false
    }
}

extension NSBHello {
    /// A Hello that asks for acked delivery (protocol 1.1) and gives the
    /// phone's resume point and location window. A 1.0 board ignores the new
    /// fields.
    public static func current(
        appVersion: String, resumeFrom position: RecordStreamPosition?, locationWindowSeconds: UInt32
    ) -> NSBHello {
        var hello = NSBHello.current(appVersion: appVersion)
        hello.recordsAck = true
        if let position, position.streamID != 0 {
            hello.streamID = position.streamID
            hello.resumeFromRseq = position.resumeFromRseq
        }
        hello.locationWindowS = locationWindowSeconds
        return hello
    }
}
