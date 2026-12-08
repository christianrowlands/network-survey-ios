import BoardProtocol
import Foundation

/// Turns framed notifications from the board's notify and indicate
/// characteristics into messages, tracking sequence gaps. Used by every
/// transport, so the simulator exercises the same path as real hardware.
///
/// Call `reset()` whenever the phone (re)subscribes, since the board restarts
/// its sequence numbers then.
///
/// With acked delivery (protocol 1.1, turned on by `beginAckedDelivery` once
/// the HelloResult confirms it) the decoder also follows the record stream:
/// it drops records that arrived before, counts exact losses from
/// `first_available_rseq`, and ignores frame sequence gaps for Records (they
/// do not count records then). The stream state survives `reset()`, so live
/// records that arrived ahead of a backlog are still recognized when the board
/// sends them again on the next connection.
public struct BoardNotificationDecoder: Sendable {
    public private(set) var records = SequenceGapDetector()
    public private(set) var status = SequenceGapDetector()
    public private(set) var raw = SequenceGapDetector()
    public private(set) var control = SequenceGapDetector()
    public private(set) var ota = SequenceGapDetector()
    /// Acked delivery is on for this connection.
    public private(set) var isAckedDelivery = false
    /// New records that arrived with acked delivery while no survey consumed
    /// them, since the last HelloResult (see `decodeRecords`).
    public private(set) var withheldRecords = 0
    private(set) var stream: RecordStreamTracker?
    private var pending = PendingStreamChange()

    private struct PendingStreamChange {
        var changed = false
        var lost = 0
        var restarted = false
        var duplicates = 0
        var discarded = 0
    }

    public init() {}

    /// Starts a new connection. Acked delivery is off until the next
    /// HelloResult turns it on; the stream position is kept.
    public mutating func reset() {
        let stream = self.stream
        self = BoardNotificationDecoder()
        self.stream = stream
    }

    /// The position to resume from, if this decoder has followed the stream before.
    public var streamPosition: RecordStreamPosition? { stream?.position }

    /// Applies the board's HelloResult. Acked delivery is on only when the
    /// phone asked for it and the board confirmed it; otherwise the connection
    /// works as in protocol 1.0. `saved` is the position the phone resumed
    /// from, used when this decoder has not followed the stream yet.
    public mutating func beginAckedDelivery(_ result: NSBHelloResult, requested: Bool, saved: RecordStreamPosition?) {
        guard requested, result.recordsAck else {
            isAckedDelivery = false
            return
        }
        var tracker = stream ?? RecordStreamTracker(saved: saved)
        let (lost, restarted) = tracker.begin(result)
        stream = tracker
        isAckedDelivery = true
        withheldRecords = 0
        note(lost: lost, restarted: restarted)
        pending.changed = true
    }

    /// What changed in the record stream since the last call, nil if nothing.
    public mutating func takeStreamUpdate() -> RecordStreamUpdate? {
        guard isAckedDelivery, pending.changed, let stream else { return nil }
        defer { pending = PendingStreamChange() }
        return RecordStreamUpdate(
            position: stream.position, lostRecords: pending.lost, restarted: pending.restarted,
            duplicateRecords: pending.duplicates, boardNextRseq: stream.boardNextRseq, drained: stream.drained,
            withheldRecords: withheldRecords, discardedRecords: pending.discarded
        )
    }

    /// Skip: discards every record the board still holds that has not
    /// arrived, through `next_rseq - 1` of the latest Status, so the next ack
    /// frees them. Returns how many that discards.
    @discardableResult
    public mutating func discardUnsent() -> Int {
        guard isAckedDelivery, var tracker = stream else { return 0 }
        let discarded = tracker.discardUnsent()
        stream = tracker
        withheldRecords = 0  // Those are discarded too.
        pending.discarded += discarded
        pending.changed = true
        return discarded
    }

    /// Whether every stored record has arrived and the board is idle.
    public var isDrained: Bool { isAckedDelivery && stream?.drained == true }

    private mutating func note(lost: Int, restarted: Bool) {
        pending.lost += lost
        pending.restarted = pending.restarted || restarted
    }

    /// Decodes one Records notification. A notification may carry several batches;
    /// the gap count is reported on the first. With acked delivery, records
    /// that arrived before are removed from their batch (a batch left empty is
    /// not returned) and frame gaps are not reported.
    ///
    /// `consumed` false: no survey takes the records (protocol.md section 8,
    /// "No survey, no acks"). With acked delivery they are then dropped
    /// without being marked as arrived, so they are never acknowledged and the
    /// board keeps them; `withheldRecords` counts them. Without acked delivery
    /// the board has already freed them, so they are returned as before.
    public mutating func decodeRecords(_ notification: Data, receivedAt: Date, consumed: Bool = true) throws -> [ReceivedRecordBatch] {
        let frame = try BoardFraming.decode(notification)
        let missed = records.observe(frame.sequence)
        return try frame.messages.enumerated().compactMap { index, bytes in
            var batch = try NSBRecordBatch(serializedBytes: bytes)
            var duplicates = 0
            if isAckedDelivery, batch.firstRseq != 0, !consumed, let tracker = stream {
                let fresh = tracker.newCount(firstRseq: batch.firstRseq, count: batch.records.count)
                if fresh > 0 {
                    withheldRecords += fresh
                    pending.changed = true
                }
                return nil
            }
            if isAckedDelivery, batch.firstRseq != 0, var tracker = stream {
                let kept = tracker.accept(firstRseq: batch.firstRseq, count: batch.records.count)
                stream = tracker
                pending.changed = true
                duplicates = batch.records.count - kept.count
                if duplicates > 0 {
                    pending.duplicates += duplicates
                    batch.records = kept.map { batch.records[$0] }
                    if batch.records.isEmpty { return nil }
                }
            }
            return ReceivedRecordBatch(
                sequence: frame.sequence,
                missedNotifications: index == 0 && !isAckedDelivery ? missed : 0,
                batch: batch,
                receivedAt: receivedAt,
                duplicateRecords: duplicates
            )
        }
    }

    public mutating func decodeStatus(_ notification: Data) throws -> [NSBBoardStatus] {
        let frame = try BoardFraming.decode(notification)
        status.observe(frame.sequence)
        let statuses = try frame.messages.map { try NSBBoardStatus(serializedBytes: $0) }
        if isAckedDelivery, var tracker = stream {
            for status in statuses {
                let (lost, restarted) = tracker.noteStatus(status)
                note(lost: lost, restarted: restarted)
            }
            stream = tracker
            pending.changed = true
        }
        return statuses
    }

    public mutating func decodeRaw(_ notification: Data, receivedAt: Date) throws -> ReceivedRawFrames {
        let frame = try BoardFraming.decode(notification)
        let missed = raw.observe(frame.sequence)
        return ReceivedRawFrames(
            sequence: frame.sequence, missedNotifications: missed,
            frames: try frame.messages.map { try NSBRawFrame(serializedBytes: $0) }, receivedAt: receivedAt
        )
    }

    /// Control indications: the raw `ControlResponse` messages, so the caller can
    /// match request IDs and decode them where needed.
    public mutating func decodeControl(_ indication: Data) throws -> [NSBControlResponse] {
        let frame = try BoardFraming.decode(indication)
        control.observe(frame.sequence)
        return try frame.messages.map { try NSBControlResponse(serializedBytes: $0) }
    }

    public mutating func decodeOtaAcks(_ notification: Data) throws -> [NSBOtaAck] {
        let frame = try BoardFraming.decode(notification)
        ota.observe(frame.sequence)
        return try frame.messages.map { try NSBOtaAck(serializedBytes: $0) }
    }
}
