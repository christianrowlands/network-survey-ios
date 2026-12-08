import Foundation
import Synchronization

/// Keeps each board's record stream position (protocol 1.1 acked delivery)
/// across reconnects and app launches, keyed by the board's stable ID (its BLE
/// identity address).
public protocol RecordStreamStore: Sendable {
    func load(_ board: BoardID) -> RecordStreamPosition?
    func save(_ position: RecordStreamPosition, for board: BoardID)
    func remove(_ board: BoardID)
}

/// Record stream positions as JSON in `UserDefaults`.
public final class UserDefaultsRecordStreamStore: RecordStreamStore, @unchecked Sendable {
    public static let defaultKey = "BoardKit.recordStreams"

    // UserDefaults is thread safe; the lock keeps read-modify-write whole.
    private let defaults: UserDefaults
    private let key: String
    private let lock = Mutex(())

    public init(defaults: UserDefaults = .standard, key: String = defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    public func load(_ board: BoardID) -> RecordStreamPosition? {
        lock.withLock { _ in all()[board.rawValue] }
    }

    public func save(_ position: RecordStreamPosition, for board: BoardID) {
        lock.withLock { _ in
            var positions = all()
            positions[board.rawValue] = position
            write(positions)
        }
    }

    public func remove(_ board: BoardID) {
        lock.withLock { _ in
            var positions = all()
            guard positions.removeValue(forKey: board.rawValue) != nil else { return }
            write(positions)
        }
    }

    private func all() -> [String: RecordStreamPosition] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: RecordStreamPosition].self, from: data)) ?? [:]
    }

    private func write(_ positions: [String: RecordStreamPosition]) {
        guard let data = try? JSONEncoder().encode(positions) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Record stream positions in memory, for tests and the simulator.
public final class InMemoryRecordStreamStore: RecordStreamStore {
    private let positions = Mutex<[BoardID: RecordStreamPosition]>([:])

    public init() {}

    public func load(_ board: BoardID) -> RecordStreamPosition? { positions.withLock { $0[board] } }
    public func save(_ position: RecordStreamPosition, for board: BoardID) { positions.withLock { $0[board] = position } }
    public func remove(_ board: BoardID) { positions.withLock { _ = $0.removeValue(forKey: board) } }
}
