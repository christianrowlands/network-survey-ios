import BoardProtocol
import Foundation
import SwiftProtobuf

/// The board side of protocol 1.1 acked delivery for `SimulatedPeripheral`
/// (protocol.md section 8): every stored record gets an rseq, records stay
/// until acknowledged, live records go out before the backlog, and a phone
/// that does not ask for acked delivery gets 1.0 behavior (freed on send,
/// oldest first). Simplified: one stream per simulated boot, no orphan policy.
struct SimulatedRecordStream: Sendable {
    struct Stored: Sendable {
        var record: NSBRecord
        var synced: Bool
        var size: Int
    }

    let capacity: Int
    /// Backlog notifications sent per tick, the spare link capacity.
    var backlogBatchesPerTick = 4
    private(set) var streamID: UInt32
    /// Stored records, consecutive rseqs from `firstAvailable`.
    private(set) var ring: [Stored] = []
    private(set) var firstAvailable: UInt32 = 1
    private(set) var dropped: UInt32 = 0
    /// AckRecords received (through_rseq), for tests.
    private(set) var acks: [UInt32] = []
    /// The last Hello asked for acked delivery.
    private(set) var acked = false
    private(set) var helloDone = false
    private var backlogCursor: UInt32 = 0
    private var liveStart: UInt32 = 0
    private var liveCursor: UInt32 = 0

    init(capacity: Int, streamID: UInt32) {
        self.capacity = capacity
        self.streamID = streamID
    }

    var nextRseq: UInt32 { firstAvailable + UInt32(ring.count) }

    /// Stores what capture produced. A full ring drops its oldest record.
    mutating func store(_ batch: NSBRecordBatch) {
        for record in batch.records {
            if ring.count >= capacity {
                ring.removeFirst()
                firstAvailable += 1
                dropped &+= 1
            }
            let size = (try? record.serializedData())?.count ?? 0
            ring.append(Stored(record: record, synced: batch.timeSynced, size: size))
        }
        backlogCursor = max(backlogCursor, firstAvailable)
        liveCursor = max(liveCursor, firstAvailable)
    }

    /// Answers Hello: turns acked delivery on when asked and sets the cursors.
    mutating func hello(_ hello: NSBHello, result: inout NSBHelloResult) {
        helloDone = result.compatible
        acked = hello.recordsAck && result.compatible
        guard acked else { return }
        let resume = hello.streamID == streamID
            ? min(max(hello.resumeFromRseq, firstAvailable), nextRseq) : firstAvailable
        backlogCursor = resume
        liveStart = nextRseq
        liveCursor = liveStart
        result.recordsAck = true
        result.streamID = streamID
        result.resumeRseq = resume
        result.firstAvailableRseq = firstAvailable
        result.nextRseq = nextRseq
        result.orphanMaxS = 14_400
    }

    /// Frees stored records up to `through_rseq`, capped at `next_rseq - 1`,
    /// sent or not: an ack past what was sent discards records (Skip).
    mutating func ack(_ ack: NSBAckRecords) {
        acks.append(ack.throughRseq)
        guard acked, ack.streamID == streamID else { return }
        let through = min(Int64(ack.throughRseq), Int64(nextRseq) - 1)
        guard through >= Int64(firstAvailable) else { return }
        let count = Int(min(through - Int64(firstAvailable) + 1, Int64(ring.count)))
        ring.removeFirst(count)
        firstAvailable += UInt32(count)
    }

    mutating func linkDropped() {
        acked = false
        helloDone = false
    }

    /// Batches to send now: every live record, then some backlog.
    mutating func nextBatches(maxMessageSize: Int) -> [NSBRecordBatch] {
        guard helloDone else { return [] }
        guard acked else {
            // 1.0: oldest first, freed on send.
            let batches = pack(from: firstAvailable, to: nextRseq, backlog: false, numbered: false, limit: maxMessageSize, maxBatches: .max)
            let sent = batches.reduce(0) { $0 + $1.records.count }
            ring.removeFirst(sent)
            firstAvailable += UInt32(sent)
            return batches
        }
        liveCursor = max(liveCursor, firstAvailable)
        backlogCursor = max(backlogCursor, firstAvailable)
        var batches = pack(from: liveCursor, to: nextRseq, backlog: false, numbered: true, limit: maxMessageSize, maxBatches: .max)
        liveCursor += UInt32(batches.reduce(0) { $0 + $1.records.count })
        let backlog = pack(
            from: backlogCursor, to: liveStart, backlog: true, numbered: true, limit: maxMessageSize, maxBatches: backlogBatchesPerTick
        )
        backlogCursor += UInt32(backlog.reduce(0) { $0 + $1.records.count })
        batches += backlog
        return batches
    }

    /// Stream fields for Status.
    func patch(_ status: inout NSBBoardStatus) {
        status.streamID = streamID
        status.firstAvailableRseq = firstAvailable
        status.nextRseq = nextRseq
        status.droppedRecords &+= dropped
        let unsent = acked ? Int(liveStart > backlogCursor ? liveStart - backlogCursor : 0) : ring.count
        status.backlogBytes = UInt32(ring.prefix(unsent).reduce(0) { $0 + $1.size + 2 })
        status.ringFillPercent = UInt32(ring.count * 100 / max(capacity, 1))
    }

    /// Splits stored records `from..<to` into batches of one time base that
    /// each fit one notification.
    private func pack(
        from: UInt32, to: UInt32, backlog: Bool, numbered: Bool, limit: Int, maxBatches: Int
    ) -> [NSBRecordBatch] {
        var batches: [NSBRecordBatch] = []
        var rseq = from
        while rseq < to, batches.count < maxBatches {
            var batch = NSBRecordBatch()
            let first = ring[Int(rseq - firstAvailable)]
            batch.timeSynced = first.synced
            if numbered {
                batch.firstRseq = rseq
                batch.backlog = backlog
            }
            var size = (try? batch.serializedData())?.count ?? 0
            while rseq < to, batch.records.count < SimulatedBoardEngine.maxRecordsPerBatch {
                let stored = ring[Int(rseq - firstAvailable)]
                let encoded = 1 + Self.varintSize(stored.size) + stored.size
                guard stored.synced == batch.timeSynced, batch.records.isEmpty || size + encoded <= limit else { break }
                batch.records.append(stored.record)
                size += encoded
                rseq += 1
            }
            batches.append(batch)
        }
        return batches
    }

    private static func varintSize(_ value: Int) -> Int {
        var size = 1
        var rest = value >> 7
        while rest > 0 {
            size += 1
            rest >>= 7
        }
        return size
    }
}
