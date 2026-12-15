import Foundation

extension BoardManager {
    /// Lets go of the boards kept connected while no survey runs, for an app
    /// going to the background: a connection keeps a board's radio busy and
    /// wakes the app for every status. Boards in a firmware update or in a
    /// connect the user started are left alone, and so is everything while a
    /// survey runs or a stopped survey still collects stored records (`drain`).
    /// A board holding records for the next survey keeps them (no survey, no
    /// acks). Returns the boards let go; `reclaimReleasedBoards` connects them
    /// again.
    @discardableResult
    public func releaseIdleBoards(keeping: Set<BoardID> = []) async -> Set<BoardID> {
        guard capture == nil, drain == nil else { return [] }
        let idle = wanted.subtracting(keeping).filter { id in
            !updating.contains(id) && (!busy.contains(id) || reconnectTasks[id] != nil)
        }
        for id in idle {
            guard capture == nil else { break }  // A survey started meanwhile.
            stopWanting(id)
            released.insert(id)
            releases[id, default: 0] += 1
            boards[id]?.isReady = false
            await transport.disconnect(id)
        }
        return released.intersection(idle)
    }

    /// Connects the boards `releaseIdleBoards` let go, as at launch: silently,
    /// waiting for one that is out of range or turned off. A board the user
    /// connected, removed or handed to an update meanwhile is left as it is.
    public func reclaimReleasedBoards() {
        let ids = released
        released = []
        for id in ids.sorted(by: { order($0) < order($1) }) where !wanted.contains(id) && !updating.contains(id) && boards[id] != nil {
            wanted.insert(id)
            startReconnect(id)
        }
    }
}
