import Foundation

/// A local message can only defer a periodic read after this client verified
/// standby itself. It cannot grant work, change a revision or renew a lease.
struct StandbyPoll {
    static let notification = Notification.Name("com.kylbutlr.app-switchr.standby-v1")
    private var revision: Int?
    private var verified = Date.distantPast
    private var verifiedUptime = -Double.infinity
    private var observed: Date?
    private var skipped = 0

    mutating func reset(standby revision: Int? = nil, now: Date = Date(),
                        uptime: Double = ProcessInfo.processInfo.systemUptime) {
        self.revision = revision
        skipped = 0
        verified = now
        verifiedUptime = uptime
        observed = nil
    }

    mutating func receive(_ note: Notification) {
        guard let revision, note.name == Self.notification,
              note.object as? String == String(revision),
              let stamp = note.userInfo?["at"] as? Double, stamp.isFinite else {
            observed = nil
            return
        }
        observed = Date(timeIntervalSince1970: stamp)
    }

    mutating func deferPeriodicRead(now: Date = Date(),
                                   uptime: Double = ProcessInfo.processInfo.systemUptime) -> Bool {
        defer { observed = nil }
        // Timer ticks can arrive slightly early compared with the completion
        // of a network read. Always require a read on the fourth tick.
        guard skipped < 3, let observed, observed >= verified,
              (0..<35).contains(now.timeIntervalSince(observed)),
              (0..<120).contains(now.timeIntervalSince(verified)),
              (0..<120).contains(uptime - verifiedUptime) else { return false }
        skipped += 1
        return true
    }
}
