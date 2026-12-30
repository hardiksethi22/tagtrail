import Foundation

public enum MovementAlertSensitivity: String, CaseIterable, Identifiable, Codable, Sendable {
    case sensitive
    case balanced
    case large

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .sensitive: "Sensitive"
        case .balanced: "Balanced"
        case .large: "Large moves"
        }
    }

    public var minStepMeters: Double {
        switch self {
        case .sensitive: 60
        case .balanced: 100
        case .large: 250
        }
    }

    public var minSingleJumpMeters: Double {
        switch self {
        case .sensitive: 150
        case .balanced: 300
        case .large: 750
        }
    }

    public var windowMS: Int64 { 3_600_000 }
    public var cooldownMS: Int64 { 900_000 }
}

public struct MovementAlert: Equatable, Sendable {
    public let deviceID: String
    public let deviceName: String
    public let latestSightingID: String
    public let reason: String
    public let distanceMeters: Double
    public let stepCount: Int
    public let timestampMS: Int64

    public init(
        deviceID: String,
        deviceName: String,
        latestSightingID: String,
        reason: String,
        distanceMeters: Double,
        stepCount: Int,
        timestampMS: Int64
    ) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.latestSightingID = latestSightingID
        self.reason = reason
        self.distanceMeters = distanceMeters
        self.stepCount = stepCount
        self.timestampMS = timestampMS
    }
}

public enum MovementDetector {
    public static func detect(
        device: TrackerDevice,
        sightings: [Sighting],
        sensitivity: MovementAlertSensitivity,
        lastNotifiedSightingID: String?,
        lastNotifiedAtMS: Int64?,
        nowMS: Int64
    ) -> MovementAlert? {
        guard device.trackingEnabled else { return nil }
        if let lastNotifiedAtMS, nowMS - lastNotifiedAtMS < sensitivity.cooldownMS {
            return nil
        }

        let cutoffMS = nowMS - sensitivity.windowMS
        let geographic = sightings
            .filter { sighting in
                guard sighting.kind == .geographic,
                      let lat = sighting.latitude, let lon = sighting.longitude,
                      lat.isFinite, lon.isFinite else { return false }
                return sighting.effectiveTimeMS >= cutoffMS
            }
            .sorted { ($0.effectiveTimeMS, $0.id) < ($1.effectiveTimeMS, $1.id) }

        guard geographic.count >= 2, let latest = geographic.last else { return nil }
        guard latest.id != lastNotifiedSightingID else { return nil }

        var consecutiveSteps = 0
        var continuousDistance = 0.0
        var index = geographic.count - 1
        while index >= 1 {
            let previous = geographic[index - 1]
            let current = geographic[index]
            guard let distance = Simplifier.distance(previous, current) else { break }
            let uncertainty = max(0, previous.accuracy ?? 0) + max(0, current.accuracy ?? 0)
            let stepThreshold = max(sensitivity.minStepMeters, uncertainty)
            if distance > stepThreshold {
                consecutiveSteps += 1
                continuousDistance += distance
                index -= 1
            } else {
                break
            }
        }

        if consecutiveSteps >= 2 {
            return MovementAlert(
                deviceID: device.id,
                deviceName: device.name,
                latestSightingID: latest.id,
                reason: "Moved continuously across \(consecutiveSteps) reports",
                distanceMeters: continuousDistance,
                stepCount: consecutiveSteps,
                timestampMS: latest.effectiveTimeMS
            )
        }

        let previous = geographic[geographic.count - 2]
        guard let latestDistance = Simplifier.distance(previous, latest) else { return nil }
        let uncertainty = max(0, previous.accuracy ?? 0) + max(0, latest.accuracy ?? 0)
        let jumpThreshold = max(sensitivity.minSingleJumpMeters, uncertainty)
        if latestDistance > jumpThreshold {
            return MovementAlert(
                deviceID: device.id,
                deviceName: device.name,
                latestSightingID: latest.id,
                reason: "Moved significantly since the previous report",
                distanceMeters: latestDistance,
                stepCount: 1,
                timestampMS: latest.effectiveTimeMS
            )
        }

        return nil
    }
}
