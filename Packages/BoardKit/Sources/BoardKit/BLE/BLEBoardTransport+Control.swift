import BoardProtocol
import Foundation

extension BLEBoardTransport {
    // MARK: - Control serialization

    func acquireControl(_ id: UUID) async {
        guard links[id]?.controlBusy == true else {
            links[id]?.controlBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            links[id]?.controlQueue.append(continuation)
        }
    }

    func releaseControl(_ id: UUID) {
        guard var link = links[id] else { return }
        if link.controlQueue.isEmpty {
            link.controlBusy = false
            links[id] = link
        } else {
            let next = link.controlQueue.removeFirst()
            links[id] = link
            next.resume()  // Ownership passes to the next sender.
        }
    }

    // MARK: - Acked delivery (protocol 1.1)

    public func recordStreamPosition(for board: BoardID) async -> RecordStreamPosition? {
        if let id = peripheral(for: board), let position = links[id]?.decoder.streamPosition { return position }
        let stable = peripheral(for: board).map(publicID) ?? board
        return stable.isStable ? streamStore.load(stable) : nil
    }

    public func setRecordsConsumed(_ consumed: Bool) -> [BoardID] {
        consumingRecords = consumed
        guard consumed else { return [] }
        return links.compactMap { id, link in
            link.state.isConnected && link.decoder.isAckedDelivery && link.decoder.withheldRecords > 0 ? publicID(id) : nil
        }
    }

    public func discardUnsentRecords(for board: BoardID) -> Int {
        guard let id = peripheral(for: board), links[id]?.decoder.isAckedDelivery == true,
              let discarded = links[id]?.decoder.discardUnsent()
        else { return 0 }
        links[id]?.acks.expedite()
        if discarded > 0 {
            Self.log.notice("discarded \(discarded, privacy: .public) records the user skipped")
        }
        publishStreamUpdate(id)
        return discarded
    }

    /// A HelloResult arrived (in order with the notifications around it):
    /// acked delivery is on for this connection only if the phone asked for it
    /// and the board confirmed it. Otherwise the connection works as in 1.0.
    func noteHelloResult(_ response: NSBControlResponse, from id: UUID) {
        guard let hello = links[id]?.pendingHello else { return }
        links[id]?.pendingHello = nil
        guard case .hello(let result)? = response.payload, response.result == .ok else {
            links[id]?.decoder.beginAckedDelivery(NSBHelloResult(), requested: false, saved: nil)
            return
        }
        let board = publicID(id)
        let saved = links[id]?.decoder.streamPosition ?? (board.isStable ? streamStore.load(board) : nil)
        links[id]?.decoder.beginAckedDelivery(result, requested: hello.recordsAck, saved: saved)
        links[id]?.acks = RecordAckSchedule(interval: timing.ackInterval)
        if links[id]?.decoder.isAckedDelivery == true, let position = links[id]?.decoder.streamPosition {
            // First contact or a restart: save the stream now, not only with the first ack.
            if board.isStable, streamStore.load(board)?.streamID != position.streamID { streamStore.save(position, for: board) }
            Self.log.info("acked delivery on: stream \(result.streamID, privacy: .public), resume \(result.resumeRseq, privacy: .public), first \(result.firstAvailableRseq, privacy: .public), next \(result.nextRseq, privacy: .public)")
        }
        publishStreamUpdate(id)
    }

    /// Sends what changed in the record stream, then acks when one is due.
    /// Called after every Records and Status notification, so acks keep
    /// flowing whenever the app is awake for board traffic, in the background too.
    func publishStreamUpdate(_ id: UUID) {
        guard let update = links[id]?.decoder.takeStreamUpdate() else { return }
        let board = publicID(id)
        if update.restarted, board.isStable { streamStore.save(update.position, for: board) }  // Mid-connection.
        eventBroadcaster.send(.recordStream(board, update))
        ackIfDue(id)
    }

    private func ackIfDue(_ id: UUID) {
        guard let link = links[id], link.state.isConnected, link.decoder.isAckedDelivery, !link.ackInFlight,
              let position = link.decoder.streamPosition,
              link.acks.isDue(position, drained: link.decoder.isDrained, now: .now)
        else { return }
        links[id]?.ackInFlight = true
        Task { await self.sendAck(position, on: id) }
    }

    /// Saves the position, then writes AckRecords. The board never answers it;
    /// the ATT write response confirms delivery. It waits its turn on the
    /// Control characteristic but holds it only for that one write.
    private func sendAck(_ position: RecordStreamPosition, on id: UUID) async {
        defer {
            links[id]?.ackInFlight = false
            ackIfDue(id)  // `through` may have moved on meanwhile.
        }
        let board = publicID(id)
        if board.isStable { streamStore.save(position, for: board) }
        var request = NSBControlRequest()
        request.requestID = 0
        request.command = .ackRecords(.with {
            $0.streamID = position.streamID
            $0.throughRseq = position.through
        })
        guard let data = try? request.serializedData() else { return }
        await acquireControl(id)
        defer { releaseControl(id) }
        guard links[id]?.state.isConnected == true, links[id]?.decoder.isAckedDelivery == true else { return }
        let started = ContinuousClock.now
        let result = await wait(.controlWrite(id), timeout: timing.gattStep) {
            central.write(data, to: .control, on: id, withResponse: true)
        }
        switch result {
        case .success:
            links[id]?.acks.sent(position, at: started)
        case .failure(let error):
            links[id]?.acks.failed(at: started)
            Self.log.notice("AckRecords through \(position.through, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
    }
}
