import Foundation

public struct PersistedTabsState: Sendable, Equatable, Codable {
    public let tabs: [SidebarTab]
    public let selectedTabID: String?

    public init(tabs: [SidebarTab], selectedTabID: String?) {
        self.tabs = tabs
        self.selectedTabID = selectedTabID
    }
}

public struct PersistedBacklogState: Sendable, Equatable, Codable {
    public let expandedSectionIDs: [String]?
    public let hideEmptySprints: Bool
    public let selectedAssigneeIDs: [String]?
    public let selectedStatusNames: [String]?
    public let excludedStatusNames: [String]?

    public init(
        expandedSectionIDs: [String]?,
        hideEmptySprints: Bool,
        selectedAssigneeIDs: [String]? = nil,
        selectedStatusNames: [String]? = nil,
        excludedStatusNames: [String]? = nil
    ) {
        self.expandedSectionIDs = expandedSectionIDs
        self.hideEmptySprints = hideEmptySprints
        self.selectedAssigneeIDs = selectedAssigneeIDs
        self.selectedStatusNames = selectedStatusNames
        self.excludedStatusNames = excludedStatusNames
    }
}

public struct PersistedInspectorLayout: Sendable, Equatable, Codable {
    public let pinnedFieldIDs: [String]

    public init(pinnedFieldIDs: [String]) {
        self.pinnedFieldIDs = pinnedFieldIDs
    }
}

public struct PersistedTicketCacheEntry: Sendable, Equatable, Codable {
    public let key: String
    public let preview: Ticket?
    public let detail: TicketDetail?

    public init(key: String, preview: Ticket?, detail: TicketDetail?) {
        self.key = key
        self.preview = preview
        self.detail = detail
    }
}

/// Coalesces and executes persistence writes on a serial background utility queue so
/// `@MainActor` UI interactions never stall waiting on JSON encoding or atomic disk I/O.
private final class PersistenceWriteCoordinator: @unchecked Sendable {
    static let shared = PersistenceWriteCoordinator()

    private enum PendingOperation {
        case write(directory: URL, encode: @Sendable () -> Data?)
        case delete
    }

    private let queue = DispatchQueue(label: "com.evaporei.jiraffe.persistence", qos: .utility)
    private let lock = NSLock()
    private var pending: [String: PendingOperation] = [:]
    private var inFlightCount = 0
    private var ensuredDirectories: Set<String> = []
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    func enqueueWrite<T: Encodable & Sendable>(_ value: T, to fileURL: URL, directory: URL) {
        let encode: @Sendable () -> Data? = { [weak self] in
            guard let self else { return nil }
            return try? self.encoder.encode(value)
        }
        enqueue(.write(directory: directory, encode: encode), for: fileURL)
    }

    func enqueueWork(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }

    func enqueueDelete(at fileURL: URL) {
        enqueue(.delete, for: fileURL)
    }

    func writeSynchronously<T: Encodable>(_ value: T, to fileURL: URL, directory: URL) {
        let key = fileURL.path
        queue.sync {
            lock.withLock {
                _ = pending.removeValue(forKey: key)
            }
            if let data = try? encoder.encode(value) {
                performWrite(data: data, to: fileURL, directory: directory)
            }
        }
    }

    func deleteSynchronously(at fileURL: URL) {
        let key = fileURL.path
        queue.sync {
            lock.withLock {
                _ = pending.removeValue(forKey: key)
            }
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    func waitIfPending(for fileURL: URL) {
        let key = fileURL.path
        let needsFlush: Bool = lock.withLock {
            pending[key] != nil || inFlightCount > 0
        }
        if needsFlush {
            queue.sync {}
        }
    }

    func waitIfPending(inDirectory directoryURL: URL) {
        let prefix = directoryURL.path
        let needsFlush: Bool = lock.withLock {
            if inFlightCount > 0 { return true }
            return pending.keys.contains { $0.hasPrefix(prefix) }
        }
        if needsFlush {
            queue.sync {}
        }
    }

    func flush() {
        queue.sync {}
    }

    private func enqueue(_ op: PendingOperation, for fileURL: URL) {
        let key = fileURL.path
        let shouldSchedule: Bool = lock.withLock {
            let alreadyQueued = pending[key] != nil
            pending[key] = op
            return !alreadyQueued
        }
        guard shouldSchedule else { return }

        queue.async { [weak self] in
            self?.drain(fileURL: fileURL, key: key)
        }
    }

    private func drain(fileURL: URL, key: String) {
        while true {
            let nextOp: PendingOperation? = lock.withLock {
                guard let op = pending.removeValue(forKey: key) else {
                    return nil
                }
                inFlightCount += 1
                return op
            }
            guard let op = nextOp else { return }
            defer {
                lock.withLock { inFlightCount -= 1 }
            }

            switch op {
            case .write(let directory, let encode):
                if let data = encode() {
                    performWrite(data: data, to: fileURL, directory: directory)
                }
            case .delete:
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    private func performWrite(data: Data, to fileURL: URL, directory: URL) {
        do {
            let dirPath = directory.path
            if !ensuredDirectories.contains(dirPath) || !FileManager.default.fileExists(atPath: dirPath) {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dirPath)
                ensuredDirectories.insert(dirPath)
            }
            try data.write(to: fileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            // Persistence failures shouldn't crash interactive UI flows.
        }
    }
}

public struct PersistenceStore: Sendable {
    public static let disabled = PersistenceStore(baseDirectoryURL: nil, isEnabled: false)

    public let baseDirectoryURL: URL?
    private let isEnabled: Bool
    private let synchronousWrites: Bool

    public init(
        baseDirectoryURL: URL? = nil,
        isEnabled: Bool = true,
        synchronousWrites: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.synchronousWrites = synchronousWrites
        if !isEnabled {
            self.baseDirectoryURL = nil
        } else if let baseDirectoryURL {
            self.baseDirectoryURL = baseDirectoryURL
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.baseDirectoryURL = appSupport.appendingPathComponent("Jiraffe", isDirectory: true)
        }
    }

    /// Blocks until all pending background persistence writes have landed on disk.
    public static func flushPendingWrites() {
        PersistenceWriteCoordinator.shared.flush()
    }

    public func flush() {
        PersistenceWriteCoordinator.shared.flush()
    }

    // MARK: - Tabs State

    public func loadTabsState() -> PersistedTabsState? {
        load(PersistedTabsState.self, filename: "tabs-state.json")
    }

    public func saveTabsState(_ state: PersistedTabsState) {
        save(state, filename: "tabs-state.json")
    }

    // MARK: - Backlog UI State

    public func loadBacklogState() -> PersistedBacklogState? {
        load(PersistedBacklogState.self, filename: "backlog-state.json")
    }

    public func saveBacklogState(_ state: PersistedBacklogState) {
        save(state, filename: "backlog-state.json")
    }

    // MARK: - Board Cache

    public func loadBoardSnapshot() -> BoardSnapshot? {
        load(BoardSnapshot.self, filename: "board-cache.json")
    }

    public func saveBoardSnapshot(_ snapshot: BoardSnapshot) {
        save(snapshot, filename: "board-cache.json")
    }

    // MARK: - Ticket Cache (Per-Ticket Files + Legacy Migration)

    private var ticketsDirectoryURL: URL? {
        baseDirectoryURL?.appendingPathComponent("tickets", isDirectory: true)
    }

    private static func safeTicketFilename(for key: String) -> String {
        let sanitized = key
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .map { ch -> Character in
                (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_")) ? ch : "_"
            }
        let stem = sanitized.isEmpty ? "UNKNOWN" : String(sanitized)
        return "\(stem).json"
    }

    public func saveTicketEntry(_ entry: PersistedTicketCacheEntry) {
        guard isEnabled, let ticketsDir = ticketsDirectoryURL else { return }
        let fileURL = ticketsDir.appendingPathComponent(Self.safeTicketFilename(for: entry.key))
        save(entry, to: fileURL, directory: ticketsDir)
    }

    public func deleteTicketEntry(key: String) {
        guard isEnabled, let ticketsDir = ticketsDirectoryURL else { return }
        let fileURL = ticketsDir.appendingPathComponent(Self.safeTicketFilename(for: key))
        delete(at: fileURL)
    }

    public func loadTicketEntry(key: String) -> PersistedTicketCacheEntry? {
        guard isEnabled, let ticketsDir = ticketsDirectoryURL else { return nil }
        let fileURL = ticketsDir.appendingPathComponent(Self.safeTicketFilename(for: key))
        if let entry = load(PersistedTicketCacheEntry.self, from: fileURL) {
            return entry
        }
        return nil
    }

    public func loadTicketCache() -> [String: PersistedTicketCacheEntry] {
        guard isEnabled, let baseDir = baseDirectoryURL, let ticketsDir = ticketsDirectoryURL else {
            return [:]
        }
        PersistenceWriteCoordinator.shared.waitIfPending(inDirectory: baseDir)

        var result: [String: PersistedTicketCacheEntry] = [:]

        // 1. Read legacy monolithic cache if present (migration compatibility)
        let legacyURL = baseDir.appendingPathComponent("tickets-cache.json")
        if let legacy = load([String: PersistedTicketCacheEntry].self, from: legacyURL) {
            result = legacy
        }

        // 2. Overlay per-ticket files (source of truth going forward)
        if let files = try? FileManager.default.contentsOfDirectory(
            at: ticketsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            let decoder = makeDecoder()
            for fileURL in files where fileURL.pathExtension == "json" {
                guard let data = try? Data(contentsOf: fileURL),
                      let entry = try? decoder.decode(PersistedTicketCacheEntry.self, from: data)
                else { continue }
                result[entry.key] = entry
            }
        }

        return result
    }

    public func saveTicketCache(_ cache: [String: PersistedTicketCacheEntry]) {
        guard isEnabled, let baseDir = baseDirectoryURL, let ticketsDir = ticketsDirectoryURL else { return }

        let expectedFilenames = Set(cache.keys.map { Self.safeTicketFilename(for: $0) })
        let legacyURL = baseDir.appendingPathComponent("tickets-cache.json")

        let cleanupWork: @Sendable () -> Void = {
            if FileManager.default.fileExists(atPath: legacyURL.path) {
                try? FileManager.default.removeItem(at: legacyURL)
            }
            if let existing = try? FileManager.default.contentsOfDirectory(
                at: ticketsDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) {
                for url in existing where url.pathExtension == "json" && !expectedFilenames.contains(url.lastPathComponent) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }

        if synchronousWrites {
            PersistenceWriteCoordinator.shared.flush()
            cleanupWork()
        } else {
            PersistenceWriteCoordinator.shared.enqueueWork(cleanupWork)
        }

        for entry in cache.values {
            let fileURL = ticketsDir.appendingPathComponent(Self.safeTicketFilename(for: entry.key))
            save(entry, to: fileURL, directory: ticketsDir)
        }
    }

    /// Removes legacy `tickets-cache.json` after per-ticket files have been written or evicted.
    public func removeLegacyTicketCacheIfPresent() {
        guard isEnabled, let baseDir = baseDirectoryURL else { return }
        let legacyURL = baseDir.appendingPathComponent("tickets-cache.json")
        if FileManager.default.fileExists(atPath: legacyURL.path) {
            delete(at: legacyURL)
        }
    }

    // MARK: - Inspector Field Layout

    public func loadInspectorLayout() -> PersistedInspectorLayout? {
        load(PersistedInspectorLayout.self, filename: "inspector-layout.json")
    }

    public func saveInspectorLayout(_ layout: PersistedInspectorLayout) {
        save(layout, filename: "inspector-layout.json")
    }

    public func clearInspectorLayout() {
        guard isEnabled, let dir = baseDirectoryURL else { return }
        delete(at: dir.appendingPathComponent("inspector-layout.json"))
    }

    // MARK: - Recent Tickets

    public func loadRecentTickets() -> [RecentTicket] {
        load([RecentTicket].self, filename: "recent-tickets.json") ?? []
    }

    public func saveRecentTickets(_ recents: [RecentTicket]) {
        save(recents, filename: "recent-tickets.json")
    }

    // MARK: - Ticket Activity (Tempo Suggestions)

    public func loadTicketActivity() -> [TempoActivityEvent] {
        load([TempoActivityEvent].self, filename: "ticket-activity.json") ?? []
    }

    public func saveTicketActivity(_ events: [TempoActivityEvent]) {
        save(events, filename: "ticket-activity.json")
    }

    // MARK: - Tempo Favorite Issues

    public func loadTempoFavorites() -> [TempoIssueSummary] {
        load([TempoIssueSummary].self, filename: "tempo-favorites.json") ?? []
    }

    public func saveTempoFavorites(_ favorites: [TempoIssueSummary]) {
        save(favorites, filename: "tempo-favorites.json")
    }

    // MARK: - File I/O

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func load<T: Decodable>(_ type: T.Type, filename: String) -> T? {
        guard isEnabled, let dir = baseDirectoryURL else { return nil }
        return load(type, from: dir.appendingPathComponent(filename))
    }

    private func load<T: Decodable>(_ type: T.Type, from fileURL: URL) -> T? {
        guard isEnabled else { return nil }
        PersistenceWriteCoordinator.shared.waitIfPending(for: fileURL)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? makeDecoder().decode(T.self, from: data)
    }

    private func save<T: Encodable & Sendable>(_ value: T, filename: String) {
        guard isEnabled, let dir = baseDirectoryURL else { return }
        save(value, to: dir.appendingPathComponent(filename), directory: dir)
    }

    private func save<T: Encodable & Sendable>(_ value: T, to fileURL: URL, directory: URL) {
        guard isEnabled else { return }
        if synchronousWrites {
            PersistenceWriteCoordinator.shared.writeSynchronously(value, to: fileURL, directory: directory)
        } else {
            PersistenceWriteCoordinator.shared.enqueueWrite(value, to: fileURL, directory: directory)
        }
    }

    private func delete(at fileURL: URL) {
        guard isEnabled else { return }
        if synchronousWrites {
            PersistenceWriteCoordinator.shared.deleteSynchronously(at: fileURL)
        } else {
            PersistenceWriteCoordinator.shared.enqueueDelete(at: fileURL)
        }
    }
}
