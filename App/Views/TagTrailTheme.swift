import AppKit
import SwiftUI
import TagTrailCore

/// Brand tokens for TagTrail: luminous teal-to-indigo trail accent paired with
/// system semantic surfaces so light, dark, and increased-contrast appearances work natively.
enum TrailStyle {
    static let teal = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.20, green: 0.84, blue: 0.77, alpha: 1)
            : NSColor(srgbRed: 0.03, green: 0.55, blue: 0.51, alpha: 1)
    })

    static let indigo = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.34, green: 0.44, blue: 0.96, alpha: 1)
            : NSColor(srgbRed: 0.22, green: 0.30, blue: 0.80, alpha: 1)
    })

    static let gradient = LinearGradient(
        colors: [teal, indigo],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static func statusColor(for state: ConnectionState) -> Color {
        switch state {
        case .ready, .noNewData: .green
        case .polling, .loading: .blue
        case .offline, .stale: .orange
        case .authenticationRequired, .error, .unsupportedDevice, .rateLimited: .red
        case .notConnected: .secondary
        }
    }
}

struct TrailBadge: View {
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: "mappin.and.ellipse")
            .font(.system(size: size * 0.54, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(TrailStyle.gradient, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .shadow(color: TrailStyle.indigo.opacity(0.28), radius: 3, y: 1)
            .accessibilityHidden(true)
    }
}

struct ConnectionBadge: View {
    let state: ConnectionState

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(TrailStyle.statusColor(for: state))
                .frame(width: 7, height: 7)
            Text(state.title)
                .lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
    }
}

enum TrailFormatters {
    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.timeStyle = .none
        return formatter
    }()

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    static func coordinate(_ sighting: Sighting) -> String {
        guard let latitude = sighting.latitude, let longitude = sighting.longitude else {
            return "Location unavailable"
        }
        return coordinate(latitude: latitude, longitude: longitude)
    }

    static func coordinate(latitude: Double, longitude: Double) -> String {
        let lat = String(format: "%.5f° %@", abs(latitude), latitude < 0 ? "S" : "N")
        let lon = String(format: "%.5f° %@", abs(longitude), longitude < 0 ? "W" : "E")
        return "\(lat), \(lon)"
    }

    static func decimalCoordinate(latitude: Double, longitude: Double) -> String {
        String(format: "%.6f, %.6f", latitude, longitude)
    }

    static func absoluteDate(_ timestampMS: Int64) -> String {
        dateTimeFormatter.string(from: Date(timeIntervalSince1970: Double(timestampMS) / 1000))
    }

    static func absoluteDay(_ timestampMS: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(timestampMS) / 1000)
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return dayFormatter.string(from: date)
    }

    static func relativeDate(_ timestampMS: Int64) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince1970 - Double(timestampMS) / 1000))
        if seconds < 45 { return "just now" }
        return relativeFormatter.localizedString(
            for: Date(timeIntervalSince1970: Double(timestampMS) / 1000),
            relativeTo: Date()
        )
    }

    static func reportTime(_ sighting: Sighting) -> String {
        let prefix = sighting.providerTimestampMS == nil ? "Recorded" : "Reported"
        return "\(prefix) \(absoluteDate(sighting.effectiveTimeMS))"
    }

    static func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
