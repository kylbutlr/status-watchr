import Foundation

/// Contains normalized metadata and an optional bounded final-reply preview. Never persist hook input or HTTP response bodies.
struct EventOutbox {
    let directory: URL
    let capacity: Int
    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Status Watchr/outbox"),
         capacity: Int = 5_000) {
        self.directory = directory
        self.capacity = min(capacity, 5_000)
    }

    func enqueue(id: String, body: Data, now: Date = Date()) throws {
        let files = try pending(now: now)
        try write([(id: id, body: body)], pending: files, now: now)
    }

    /// Use a single inventory for the entire synchronous write. Re-scanning after
    /// each file makes a large offline queue quadratic and can age out new files.
    func write(_ events: [(id: String, body: Data)], pending: [URL], now: Date) throws {
        guard !events.isEmpty else { return }
        if pending.count + events.count > capacity {
            let paths = Set(pending.map { $0.deletingPathExtension().lastPathComponent })
            guard paths.union(events.map(\.id)).count <= capacity else { throw CocoaError(.fileWriteOutOfSpace) }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (id, body) in events {
            guard id.range(of: "^[a-zA-Z0-9-]{1,100}$", options: .regularExpression) != nil else { throw CocoaError(.fileWriteInvalidFileName) }
            let target = directory.appendingPathComponent(id + ".json")
            try body.write(to: target, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600, .modificationDate: now], ofItemAtPath: target.path)
        }
    }

    func pending(now: Date = Date()) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter { $0.pathExtension == "json" }
        var retained: [(URL, Date)] = []
        for file in files {
            let date = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast
            if now.timeIntervalSince(date) > 7 * 86_400 { try FileManager.default.removeItem(at: file) }
            else { retained.append((file, date)) }
        }
        return retained.sorted { $0.1 < $1.1 }.map(\.0)
    }
}
