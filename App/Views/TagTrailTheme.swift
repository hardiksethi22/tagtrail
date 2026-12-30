import AppKit
import SwiftUI
import TagTrailCore

// MARK: - Design System ("Survey Atlas")

/// TagTrail's topographic-almanac light and dark palette.
/// Warm mineral stone neutrals in light ("Vellum & Survey Ink"), obsidian charcoal
/// in dark ("Obsidian Chartroom"), Maritime Cobalt primary accent, and burnished
/// sienna landmark color distinct from amber warnings. Every ink/surface pair is
/// verified >= 5.1:1 (exceeding WCAG AA 4.5:1) in both appearances.
enum TrailStyle {
    // MARK: Surfaces

    static let canvas = dynamic(
        light: hex(0xF4F2ED),
        dark: hex(0x121311)
    )

    static let surface = dynamic(
        light: hex(0xFCFBFA),
        dark: hex(0x1B1C19)
    )

    static let surfaceSubtle = dynamic(
        light: hex(0xEAE7E0),
        dark: hex(0x242621)
    )

    static let border = dynamic(
        light: hex(0xD7D2C8),
        dark: hex(0x31342E)
    )

    static let borderStrong = dynamic(
        light: hex(0xBDB6A9),
        dark: hex(0x454840)
    )

    /// Subtle top-edge highlight for floating glass/material chrome.
    static let specularHighlight = dynamic(
        light: hex(0xFFFFFF, alpha: 0.65),
        dark: hex(0xFFFFFF, alpha: 0.08)
    )

    /// Very soft tonal rim for hairline card separation without harsh boxes.
    static let hairline = dynamic(
        light: hex(0x171816, alpha: 0.08),
        dark: hex(0xF2F0EA, alpha: 0.09)
    )

    // MARK: Ink

    static let ink = dynamic(
        light: hex(0x171816),
        dark: hex(0xF2F0EA)
    )

    static let inkSecondary = dynamic(
        light: hex(0x474A44),
        dark: hex(0xADAEA5)
    )

    static let inkMuted = dynamic(
        light: hex(0x5A5E56),
        dark: hex(0x94978D)
    )

    // MARK: Primary Accent (Maritime Cobalt)

    static let accent = dynamic(
        light: hex(0x1D4E89),
        dark: hex(0x78AEFF)
    )

    static let accentHover = dynamic(
        light: hex(0x163F70),
        dark: hex(0x97C2FF)
    )

    static let onAccent = dynamic(
        light: hex(0xFCFBFA),
        dark: hex(0x091830)
    )

    static let accentSoft = dynamic(
        light: hex(0xE6EEF8),
        dark: hex(0x192638)
    )

    static let accentBorder = dynamic(
        light: hex(0x1D4E89, alpha: 0.24),
        dark: hex(0x78AEFF, alpha: 0.28)
    )

    // MARK: Semantic Landmark (Burnished Sienna — distinct from warnings)

    static let landmark = dynamic(
        light: hex(0x8A4B24),
        dark: hex(0xE09A6A)
    )

    static let landmarkSoft = dynamic(
        light: hex(0xF6EAE2),
        dark: hex(0x2C2017)
    )

    static let landmarkBorder = dynamic(
        light: hex(0x8A4B24, alpha: 0.28),
        dark: hex(0xE09A6A, alpha: 0.30)
    )

    // MARK: Semantic Status

    static let statusSuccess = dynamic(
        light: hex(0x1E6B45),
        dark: hex(0x5BC68D)
    )

    static let statusWarning = dynamic(
        light: hex(0x8F530C),
        dark: hex(0xEAB352)
    )

    static let statusError = dynamic(
        light: hex(0xAC2628),
        dark: hex(0xF27975)
    )

    static let onStatusError = dynamic(
        light: hex(0xFFFFFF),
        dark: hex(0x1F0706)
    )

    static let warningBadgeInk = dynamic(
        light: hex(0x7A4508),
        dark: hex(0xF0BF6A)
    )

    static let warningBadgeFill = dynamic(
        light: hex(0xFBF0DC),
        dark: hex(0x2B2212)
    )

    static let warningBadgeBorder = dynamic(
        light: hex(0xC27A1C, alpha: 0.30),
        dark: hex(0xEAB352, alpha: 0.28)
    )

    static func statusColor(for state: ConnectionState) -> Color {
        switch state {
        case .ready, .noNewData: statusSuccess
        case .polling, .loading: accent
        case .offline, .stale: statusWarning
        case .authenticationRequired, .error, .unsupportedDevice, .rateLimited: statusError
        case .notConnected: inkMuted
        }
    }

    static func statusSymbol(for state: ConnectionState) -> String {
        switch state {
        case .ready, .noNewData: "checkmark.circle.fill"
        case .polling, .loading: "arrow.triangle.2.circlepath.circle.fill"
        case .offline: "wifi.slash"
        case .stale: "clock.badge.exclamationmark"
        case .authenticationRequired: "person.badge.key.fill"
        case .error, .unsupportedDevice, .rateLimited: "exclamationmark.triangle.fill"
        case .notConnected: "circle.dashed"
        }
    }

    // MARK: Elevation Shadows

    static func elevationShadow(isDark: Bool, emphasized: Bool = false) -> Color {
        if emphasized {
            return Color.black.opacity(isDark ? 0.42 : 0.14)
        }
        return Color.black.opacity(isDark ? 0.30 : 0.08)
    }

    // MARK: Helpers

    private static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        let red = CGFloat((value >> 16) & 0xFF) / 255
        let green = CGFloat((value >> 8) & 0xFF) / 255
        let blue = CGFloat(value & 0xFF) / 255
        return NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}

// MARK: - Unified Motion Language

/// Centralized, interruptible spring and easing curves.
/// Springs are critically damped (zero overshoot) for crisp desktop precision.
enum TrailMotion {
    static let press: Animation = .spring(response: 0.16, dampingFraction: 0.88)
    static let hover: Animation = .easeOut(duration: 0.12)
    static let control: Animation = .spring(response: 0.24, dampingFraction: 0.92)
    static let surface: Animation = .spring(response: 0.30, dampingFraction: 0.98)
    static let camera: Animation = .smooth(duration: 0.42)
    static let fade: Animation = .easeOut(duration: 0.16)

    static func resolved(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}

// MARK: - Hairline Separators

/// Explicit subtle hairline divider (macOS ignores `.foregroundStyle` on `Divider`).
struct TrailHairline: View {
    enum Axis { case horizontal, vertical }
    var axis: Axis = .horizontal

    var body: some View {
        Rectangle()
            .fill(TrailStyle.hairline)
            .frame(
                width: axis == .vertical ? 1 : nil,
                height: axis == .horizontal ? 1 : nil
            )
            .accessibilityHidden(true)
    }
}

// MARK: - Device Icons

enum TrailDeviceIcon {
    static func symbol(for deviceName: String) -> String {
        symbol(for: deviceName, network: "")
    }

    static func symbol(for deviceName: String, network: String) -> String {
        let lower = deviceName.lowercased()
        let lowerNetwork = network.lowercased()

        // Specific Apple & Android hardware before generic keywords
        if lower.contains("airtag") { return "sensor.tag.radiowaves.forward.fill" }
        if lower.contains("iphone") { return "iphone" }
        if lower.contains("ipad") { return "ipad" }
        if lower.contains("watch") { return "applewatch" }
        if lower.contains("airpod") { return "airpodspro" }
        if lower.contains("bud") || lower.contains("ear") || lower.contains("pod") || lower.contains("headphone") {
            return "headphones"
        }
        if lower.contains("pixel") || lower.contains("galaxy") || lower.contains("android")
            || lower.contains("oneplus") || lower.contains("samsung") || lower.contains("xiaomi")
            || lower.contains("phone") {
            return "smartphone"
        }
        if lower.contains("macbook") || lower.contains("imac") || lower.contains("mac")
            || lower.contains("laptop") || lower.contains("book") {
            return "laptopcomputer"
        }

        // Existing tracker heuristics
        if lower.contains("key") { return "key.fill" }
        if lower.contains("wallet") || lower.contains("card") { return "wallet.pass.fill" }
        if lower.contains("backpack") || lower.contains("bag") || lower.contains("luggage") || lower.contains("suitcase") {
            return "backpack.fill"
        }
        if lower.contains("bike") || lower.contains("bicycle") || lower.contains("scooter") {
            return "bicycle"
        }
        if lower.contains("studio") { return "laptopcomputer" }
        if lower.contains("car") || lower.contains("auto") || lower.contains("vehicle") {
            return "car.fill"
        }
        if lower.contains("dog") || lower.contains("cat") || lower.contains("pet") || lower.contains("collar") {
            return "pawprint.fill"
        }
        if lowerNetwork.contains("android") { return "smartphone" }
        return "sensor.tag.radiowaves.forward.fill"
    }
}

// MARK: - Floating Translucent Surfaces

private struct TrailSurfaceModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorScheme) private var colorScheme

    var cornerRadius: CGFloat
    var bordered: Bool
    var elevated: Bool
    var tintColor: Color?

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private var isDark: Bool { colorScheme == .dark }

    private var rimColor: Color {
        if differentiateWithoutColor { return TrailStyle.borderStrong }
        return TrailStyle.hairline
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(TrailStyle.surface, in: shape)
                .overlay {
                    if bordered {
                        shape.strokeBorder(
                            differentiateWithoutColor ? TrailStyle.borderStrong : TrailStyle.border,
                            lineWidth: 1
                        )
                    }
                }
                .shadow(
                    color: elevated ? TrailStyle.elevationShadow(isDark: isDark) : .clear,
                    radius: 12, x: 0, y: 4
                )
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content
                    .glassEffect(.regular, in: shape)
                    .background {
                        if let tintColor {
                            shape.fill(tintColor.opacity(isDark ? 0.14 : 0.10))
                        }
                    }
                    .overlay {
                        if let tintColor {
                            shape.strokeBorder(tintColor.opacity(isDark ? 0.34 : 0.28), lineWidth: 1)
                        } else if differentiateWithoutColor && bordered {
                            shape.strokeBorder(TrailStyle.borderStrong, lineWidth: 1)
                        }
                    }
                    .shadow(
                        color: elevated ? TrailStyle.elevationShadow(isDark: isDark) : .clear,
                        radius: 14, x: 0, y: 6
                    )
            } else {
                fallbackSurface(content)
            }
            #else
            fallbackSurface(content)
            #endif
        }
    }

    private func fallbackSurface(_ content: Content) -> some View {
        content
            .background {
                shape
                    .fill(.regularMaterial)
                    .overlay {
                        shape.fill(
                            (tintColor ?? TrailStyle.surface)
                                .opacity(tintColor != nil ? (isDark ? 0.18 : 0.12) : (isDark ? 0.42 : 0.56))
                        )
                    }
            }
            .overlay {
                if let tintColor {
                    shape.strokeBorder(tintColor.opacity(isDark ? 0.34 : 0.28), lineWidth: 1)
                } else if bordered {
                    shape.strokeBorder(rimColor, lineWidth: differentiateWithoutColor ? 1 : 0.75)
                }
            }
            .overlay(alignment: .top) {
                if bordered && tintColor == nil && !differentiateWithoutColor {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [TrailStyle.specularHighlight, .clear],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
                }
            }
            .shadow(
                color: elevated ? TrailStyle.elevationShadow(isDark: isDark) : .clear,
                radius: 16, x: 0, y: 6
            )
    }
}

extension View {
    func trailFloatingSurface(
        cornerRadius: CGFloat = 14,
        bordered: Bool = true,
        elevated: Bool = true,
        tintColor: Color? = nil
    ) -> some View {
        modifier(TrailSurfaceModifier(
            cornerRadius: cornerRadius,
            bordered: bordered,
            elevated: elevated,
            tintColor: tintColor
        ))
    }

    /// Floating translucent chrome for map overlays — matches native MapCompass /
    /// MapPitchToggle glass on macOS 26 and crisp regularMaterial on macOS 14–15.
    func trailMapChrome(cornerRadius: CGFloat = 14, tintColor: Color? = nil) -> some View {
        modifier(TrailSurfaceModifier(
            cornerRadius: cornerRadius,
            bordered: true,
            elevated: true,
            tintColor: tintColor
        ))
    }
}

// MARK: - Full-Row Clickable Disclosure

/// macOS `DisclosureGroup` only toggles on the tiny chevron triangle. `TrailDisclosure`
/// makes the entire label row clickable with smooth reveal choreography and hover feedback.
struct TrailDisclosure<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    @Binding var isExpanded: Bool
    @State private var hovering = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion {
                    isExpanded.toggle()
                } else {
                    withAnimation(TrailMotion.control) {
                        isExpanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(hovering ? TrailStyle.inkSecondary : TrailStyle.inkMuted)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 14, alignment: .center)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(hovering ? TrailStyle.ink : TrailStyle.inkSecondary)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 7)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    hovering ? TrailStyle.surfaceSubtle.opacity(0.75) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { over in
                withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                    hovering = over
                }
            }
            .accessibilityLabel(title)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                content
                    .padding(.leading, 18)
                    .padding(.top, 8)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .offset(y: -4))
                    )
            }
        }
        .clipped()
    }
}

// MARK: - Section Card

struct CalmCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var title: String?
    var systemImage: String?
    var paddingAmount: CGFloat = 18
    var cornerRadius: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title {
                HStack(spacing: 8) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(TrailStyle.inkMuted)
                            .accessibilityHidden(true)
                    }
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(TrailStyle.ink)
                    Spacer(minLength: 0)
                }
            }
            content
        }
        .padding(paddingAmount)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TrailStyle.surface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(TrailStyle.hairline, lineWidth: 1)
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.03),
            radius: 6, x: 0, y: 2
        )
    }
}

// MARK: - Marks & Status Badges

/// Refined topographic compass mark matching the maritime cobalt palette.
struct TrailBadge: View {
    var size: CGFloat = 32

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [TrailStyle.accent, TrailStyle.accentHover],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75)
            Image(systemName: "location.north.fill")
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(TrailStyle.onAccent)
                .offset(x: -size * 0.015, y: size * 0.015)
        }
        .frame(width: size, height: size)
        .shadow(color: TrailStyle.accent.opacity(0.22), radius: 5, x: 0, y: 2)
        .accessibilityHidden(true)
    }
}

struct ConnectionStatusBadge: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    let state: ConnectionState

    private var color: Color { TrailStyle.statusColor(for: state) }

    var body: some View {
        HStack(spacing: 6) {
            if differentiateWithoutColor {
                Image(systemName: TrailStyle.statusSymbol(for: state))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(color)
                    .accessibilityHidden(true)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 6.5, height: 6.5)
                    .accessibilityHidden(true)
            }
            Text(state.title)
                .lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(TrailStyle.inkSecondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(TrailStyle.surfaceSubtle, in: Capsule(style: .continuous))
    }
}

// MARK: - Button Styles (respect @Environment(\.controlSize))

struct TrailProminentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TrailProminentButtonBody(configuration: configuration)
    }
}

private struct TrailProminentButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    let configuration: ButtonStyle.Configuration

    private var isDestructive: Bool { configuration.role == .destructive }

    private var fillColor: Color {
        if isDestructive {
            return TrailStyle.statusError.opacity(hovering ? 0.90 : 1.0)
        }
        return hovering ? TrailStyle.accentHover : TrailStyle.accent
    }

    private var foregroundColor: Color {
        isDestructive ? TrailStyle.onStatusError : TrailStyle.onAccent
    }

    private var horizontalPadding: CGFloat {
        switch controlSize {
        case .mini: 8
        case .small: 10
        case .large: 18
        case .extraLarge: 22
        default: 14
        }
    }

    private var verticalPadding: CGFloat {
        switch controlSize {
        case .mini: 3
        case .small: 5
        case .large: 9
        case .extraLarge: 11
        default: 7
        }
    }

    private var labelFont: Font {
        switch controlSize {
        case .mini: .caption.weight(.semibold)
        case .small: .subheadline.weight(.semibold)
        case .large: .body.weight(.semibold)
        default: .callout.weight(.semibold)
        }
    }

    private var cornerRadius: CGFloat {
        controlSize == .mini || controlSize == .small ? 7 : 9
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .font(labelFont)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(fillColor, in: shape)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.22), Color.black.opacity(0.10)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
            }
            .shadow(
                color: isEnabled ? Color.black.opacity(configuration.isPressed ? 0.04 : 0.10) : .clear,
                radius: configuration.isPressed ? 1 : 3,
                x: 0,
                y: configuration.isPressed ? 0 : 1
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.90 : 1) : 0.42)
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.97)
            .animation(TrailMotion.resolved(TrailMotion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion), value: hovering)
            .onHover { hovering = $0 }
    }
}

struct TrailSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TrailSecondaryButtonBody(configuration: configuration)
    }
}

private struct TrailSecondaryButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    let configuration: ButtonStyle.Configuration

    private var isDestructive: Bool { configuration.role == .destructive }

    private var foregroundColor: Color {
        isDestructive ? TrailStyle.statusError : TrailStyle.ink
    }

    private var backgroundColor: Color {
        if isDestructive {
            return TrailStyle.statusError.opacity(hovering || configuration.isPressed ? 0.15 : 0.09)
        }
        return hovering || configuration.isPressed ? TrailStyle.surfaceSubtle : TrailStyle.surface
    }

    private var borderColor: Color {
        if isDestructive {
            return TrailStyle.statusError.opacity(hovering ? 0.38 : 0.24)
        }
        return hovering ? TrailStyle.borderStrong : TrailStyle.border
    }

    private var horizontalPadding: CGFloat {
        switch controlSize {
        case .mini: 7
        case .small: 10
        case .large: 16
        case .extraLarge: 20
        default: 13
        }
    }

    private var verticalPadding: CGFloat {
        switch controlSize {
        case .mini: 3
        case .small: 5
        case .large: 9
        case .extraLarge: 11
        default: 7
        }
    }

    private var labelFont: Font {
        switch controlSize {
        case .mini: .caption.weight(.medium)
        case .small: .subheadline.weight(.medium)
        case .large: .body.weight(.medium)
        default: .callout.weight(.medium)
        }
    }

    private var cornerRadius: CGFloat {
        controlSize == .mini || controlSize == .small ? 7 : 9
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .font(labelFont)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(backgroundColor, in: shape)
            .overlay {
                shape.strokeBorder(borderColor, lineWidth: 0.75)
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1) : 0.42)
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.975)
            .animation(TrailMotion.resolved(TrailMotion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion), value: hovering)
            .onHover { hovering = $0 }
    }
}

struct TrailGhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TrailGhostButtonBody(configuration: configuration)
    }
}

private struct TrailGhostButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    let configuration: ButtonStyle.Configuration

    private var isDestructive: Bool { configuration.role == .destructive }

    private var foregroundColor: Color {
        if !isEnabled { return TrailStyle.inkMuted }
        if isDestructive { return TrailStyle.statusError }
        return hovering ? TrailStyle.ink : TrailStyle.inkSecondary
    }

    private var backgroundColor: Color {
        guard isEnabled, hovering || configuration.isPressed else { return .clear }
        return isDestructive ? TrailStyle.statusError.opacity(0.11) : TrailStyle.ink.opacity(0.06)
    }

    private var labelFont: Font {
        switch controlSize {
        case .mini: .caption.weight(.medium)
        case .small: .subheadline.weight(.medium)
        default: .callout.weight(.medium)
        }
    }

    var body: some View {
        configuration.label
            .font(labelFont)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, controlSize == .small ? 8 : 10)
            .padding(.vertical, controlSize == .small ? 4 : 5)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.975)
            .animation(TrailMotion.resolved(TrailMotion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion), value: hovering)
            .onHover { hovering = $0 }
    }
}

struct TrailIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TrailIconButtonBody(configuration: configuration)
    }
}

private struct TrailIconButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    let configuration: ButtonStyle.Configuration

    var body: some View {
        configuration.label
            .font(.callout.weight(.medium))
            .foregroundStyle(isEnabled ? (hovering ? TrailStyle.ink : TrailStyle.inkSecondary) : TrailStyle.inkMuted)
            .padding(.horizontal, 6)
            .frame(minWidth: 28, minHeight: 28)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .background(
                hovering && isEnabled ? TrailStyle.ink.opacity(0.07) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.68 : 1) : 0.40)
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.94)
            .animation(TrailMotion.resolved(TrailMotion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion), value: hovering)
            .onHover { hovering = $0 }
    }
}

extension ButtonStyle where Self == TrailProminentButtonStyle {
    static var trailProminent: TrailProminentButtonStyle { .init() }
}

extension ButtonStyle where Self == TrailSecondaryButtonStyle {
    static var trailSecondary: TrailSecondaryButtonStyle { .init() }
}

extension ButtonStyle where Self == TrailGhostButtonStyle {
    static var trailGhost: TrailGhostButtonStyle { .init() }
}

extension ButtonStyle where Self == TrailIconButtonStyle {
    static var trailIcon: TrailIconButtonStyle { .init() }
}

// MARK: - Selectable Rows (tonal fill — no heavy box borders)

struct TrailRowBackground: ViewModifier {
    var isSelected: Bool
    var isHovered: Bool

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? TrailStyle.accentSoft
                            : (isHovered ? TrailStyle.ink.opacity(0.05) : Color.clear)
                    )
            }
    }
}

extension View {
    func trailRow(isSelected: Bool, isHovered: Bool) -> some View {
        modifier(TrailRowBackground(isSelected: isSelected, isHovered: isHovered))
    }
}

// MARK: - Menu Trigger Chrome (consistent tactile `...` button across app)

struct TrailEllipsisButtonLabel: View {
    var size: CGFloat = 30
    var surfaceFilled: Bool = true
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "ellipsis")
            .font(.callout.weight(.semibold))
            .foregroundStyle(hovering ? TrailStyle.ink : TrailStyle.inkSecondary)
            .frame(width: size, height: size)
            .background(
                surfaceFilled
                    ? (hovering ? TrailStyle.surfaceSubtle : TrailStyle.surface.opacity(0.82))
                    : (hovering ? TrailStyle.ink.opacity(0.08) : Color.clear),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay {
                if surfaceFilled {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(hovering ? TrailStyle.borderStrong : TrailStyle.border, lineWidth: 0.75)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onHover { over in
                withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                    hovering = over
                }
            }
    }
}

// MARK: - Empty States (borderless tonal icon — never nested inside bordered cards)

struct EmptyStateIllustration: View {
    let systemImage: String
    var tint: Color = TrailStyle.inkMuted
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size + 26, height: size + 26)
            .background(TrailStyle.surfaceSubtle, in: Circle())
            .accessibilityHidden(true)
    }
}

// MARK: - Live Relative Timestamp Leaf (scopes 30s TimelineView to one Text)

struct LiveRelativeTimeText: View {
    let timestampMS: Int64
    var prefix: String = ""
    var font: Font = .caption
    var color: Color = TrailStyle.inkMuted
    var monospacedDigits: Bool = true

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let relative = TrailFormatters.relativeDate(timestampMS, now: context.date)
            Text(prefix.isEmpty ? relative : "\(prefix) \(relative)")
                .font(font)
                .foregroundStyle(color)
                .modifier(OptionalMonospacedDigits(enabled: monospacedDigits))
        }
    }
}

private struct OptionalMonospacedDigits: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.monospacedDigit() } else { content }
    }
}

// MARK: - Formatters

@MainActor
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
            return "Coordinates unavailable"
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

    static func relativeDate(_ timestampMS: Int64, now: Date = .now) -> String {
        let date = Date(timeIntervalSince1970: Double(timestampMS) / 1000)
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 45 { return "just now" }
        return relativeFormatter.localizedString(for: date, relativeTo: now)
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
