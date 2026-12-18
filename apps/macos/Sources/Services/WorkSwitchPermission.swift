import Foundation

struct WorkSwitchPermission: Decodable {
    let configured: Bool
    let state: String
    let revision: Int
    let leaseSeconds: Double

    var valid: Bool {
        ["active", "standby", "unavailable"].contains(state) && revision >= 0 &&
        leaseSeconds.isFinite && (0...60).contains(leaseSeconds)
    }
    var label: String? {
        guard configured else { return nil }
        return state == "active" ? "Switchr: On" : state == "standby" ? "Switchr: Off" : "Switchr: Pending"
    }
}

/// The control timer is anchored to the start of verification, never the response.
struct PermissionRead {
    let wall: Date
    let uptime: TimeInterval
    init(wall: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.wall = wall
        self.uptime = uptime
    }
    func elapsed(now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double {
        max(0, now.timeIntervalSince(wall), uptime - self.uptime)
    }
}

struct WorkSwitchLease {
    private var permission: WorkSwitchPermission?
    private var expiresAt = -Double.infinity
    private var expiresUptime = -Double.infinity
    var label: String? {
        guard let permission else { return "Switchr: Pending" }
        guard permission.configured else { return nil }
        if permission.state == "active" && !allowsWork() { return "Switchr: Pending" }
        if permission.state == "standby" && !isConfirmedStandby() { return "Switchr: Pending" }
        return permission.label
    }
    func allowsWork(now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        permission?.state == "active" && now.timeIntervalSince1970 < expiresAt && uptime < expiresUptime
    }
    func isConfirmedStandby(now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        permission?.configured == true && permission?.state == "standby"
            && now.timeIntervalSince1970 < expiresAt && uptime < expiresUptime
    }
    mutating func accept(_ permission: WorkSwitchPermission, elapsed: Double,
                         now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard permission.valid else { invalidate(); return }
        self.permission = permission
        // Switchr grants zero seconds of *work* when Off. A verified Off
        // observation may suppress local scans until the next mandatory read.
        // Only the active state can authorize work, with its original lease.
        let standby = permission.configured && permission.state == "standby" && permission.leaseSeconds == 0
        let remaining = max(0, (standby ? 120 : permission.leaseSeconds) - elapsed)
        expiresAt = now.timeIntervalSince1970 + remaining
        expiresUptime = uptime + remaining
    }
    /// Uploads can only renew an unexpired, independently authenticated active revision.
    /// A direct read, a failure or a switch invalidation fences out all older replies.
    private(set) var epoch = 0
    private var latestUpload = -Double.infinity
    mutating func fenceUploads() { epoch += 1; latestUpload = -.infinity }

    mutating func renew(_ next: WorkSwitchPermission, started: PermissionRead, epoch: Int,
                        now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double? {
        let age = started.elapsed(now: now, uptime: uptime)
        guard epoch == self.epoch, started.uptime > latestUpload, age < 30,
              allowsWork(now: now, uptime: uptime), next.valid, next.state == "active",
              next.configured == permission?.configured, next.revision == permission?.revision,
              next.leaseSeconds > age else { return nil }
        latestUpload = started.uptime
        accept(next, elapsed: age, now: now, uptime: uptime)
        return min(30, next.leaseSeconds) - age
    }

    mutating func invalidate() { fenceUploads(); permission = nil; expiresAt = -.infinity; expiresUptime = -.infinity }
}
