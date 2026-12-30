import Foundation
import TagTrailCore

enum SchedulingPolicy {
    static func eligibleDevices(_ devices: [TrackerDevice], nowMS: Int64, intervalMinutes: Int) -> [TrackerDevice] {
        guard intervalMinutes > 0 else { return [] }
        let intervalMS = Int64(max(5, intervalMinutes)) * 60_000
        return devices.filter { device in
            guard device.trackingEnabled else { return false }
            guard let lastAttemptMS = device.lastAttemptMS else { return true }
            if lastAttemptMS > nowMS + 86_400_000 { return true }
            return nowMS - lastAttemptMS >= intervalMS
        }
        .sorted { ($0.lastAttemptMS ?? 0, $0.id) < ($1.lastAttemptMS ?? 0, $1.id) }
    }
}
