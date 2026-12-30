import SwiftUI
import TagTrailCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    @Binding var showingGoogleSignIn: Bool
    @Binding var importingCredentials: Bool
    @Binding var showingBrowserSetup: Bool

    @State private var confirmingDisconnect = false
    @State private var showingAppleSignIn = false

    private var hasMultipleNetworks: Bool {
        Set(model.devices.map(\.network)).count > 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sidebarHeader
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            TrailHairline()

            ScrollView {
                trackerList
            }
            .scrollIndicators(.automatic)

            TrailHairline()

            accountFooter
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
        }
        .background(reduceTransparency ? TrailStyle.canvas : Color.clear)
        .sheet(isPresented: $showingAppleSignIn) {
            AppleSignInView()
                .environment(model)
        }
        .confirmationDialog(
            "Disconnect Google Account?",
            isPresented: $confirmingDisconnect,
            titleVisibility: .visible
        ) {
            Button("Disconnect", role: .destructive) {
                Task { await model.disconnectGoogle() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved Google credentials will be removed from this Mac. Your local location history stays intact.")
        }
    }

    // MARK: Header

    private var sidebarHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Text("Trackers")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(TrailStyle.ink)
                    .lineLimit(1)

                if !model.devices.isEmpty {
                    Text("\(model.devices.count)")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(TrailStyle.inkSecondary)
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(TrailStyle.ink.opacity(0.06), in: Capsule(style: .continuous))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel(model.devices.isEmpty ? "Trackers" : "Trackers, \(model.devices.count)")

            Spacer(minLength: 4)

            modePill
        }
    }

    private var modePill: some View {
        Text(model.isDemoMode ? "Demo" : "Live")
            .font(.caption.weight(.semibold))
            .foregroundStyle(model.isDemoMode ? TrailStyle.warningBadgeInk : TrailStyle.accent)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7.5)
            .padding(.vertical, 2)
            .background(
                model.isDemoMode ? TrailStyle.warningBadgeFill : TrailStyle.accentSoft,
                in: Capsule(style: .continuous)
            )
            .accessibilityLabel(model.isDemoMode ? "Demo mode" : "Live mode")
    }

    // MARK: Tracker list

    private var trackerList: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            if model.devices.isEmpty {
                emptyTrackerState
                    .padding(.horizontal, 6)
                    .padding(.top, 14)
            } else {
                ForEach(model.devices) { device in
                    let isRinging = model.ringingDeviceID == device.id
                    let isSoundBusy = model.soundBusyDeviceID == device.id
                    TrackerSidebarRow(
                        device: device,
                        latestSighting: model.deviceLatestSightings[device.id],
                        latestLabel: model.deviceLatestLabels[device.id],
                        selected: device.id == model.selectedDeviceID,
                        isLocating: model.pollingDeviceID == device.id,
                        isRinging: isRinging,
                        isSoundBusy: isSoundBusy,
                        canPlaySound: model.canPlaySound,
                        showNetworkTag: hasMultipleNetworks,
                        onSelect: { model.selectDevice(device.id) },
                        onToggleTracking: { enabled in
                            Task { await model.setTracked(enabled, deviceID: device.id) }
                        },
                        onToggleSound: {
                            Task {
                                if isRinging {
                                    await model.stopSound(deviceID: device.id)
                                } else {
                                    await model.startSound(deviceID: device.id)
                                }
                            }
                        }
                    )
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var emptyTrackerState: some View {
        VStack(alignment: .leading, spacing: 12) {
            EmptyStateIllustration(
                systemImage: "sensor.tag.radiowaves.forward",
                tint: model.isDemoMode ? TrailStyle.inkMuted : TrailStyle.accent,
                size: 20
            )
            VStack(alignment: .leading, spacing: 4) {
                Text("No trackers found")
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                Text(
                    model.isDemoMode
                        ? "Demo trackers appear once the workspace finishes loading."
                        : "Sign in with Google to load your Find Hub trackers."
                )
                .font(.callout)
                .foregroundStyle(TrailStyle.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !model.isDemoMode {
                Button {
                    showingGoogleSignIn = true
                } label: {
                    Text("Sign in with Google…")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.trailProminent)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    // MARK: Account & Status Footer

    private var accountFooter: some View {
        HStack(spacing: 10) {
            footerIndicator
                .frame(width: 14, height: 14)

            VStack(alignment: .leading, spacing: 1) {
                Text(footerTitle)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(TrailStyle.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)

                footerSubtitle
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            Menu {
                accountMenuContent
            } label: {
                TrailEllipsisButtonLabel(size: 26, surfaceFilled: false)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Account and sign-in options")
            .accessibilityLabel("Account and sign-in options")
        }
        .frame(minHeight: 38)
        .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: model.isBusy)
        .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: model.connectionState)
    }

    @ViewBuilder
    private var footerIndicator: some View {
        if model.isBusy || model.connectionState == .loading {
            ProgressView()
                .controlSize(.mini)
                .accessibilityHidden(true)
        } else if differentiateWithoutColor {
            Image(systemName: model.isDemoMode ? "circle.dashed" : TrailStyle.statusSymbol(for: model.connectionState))
                .font(.caption.weight(.semibold))
                .foregroundStyle(model.isDemoMode ? TrailStyle.warningBadgeInk : TrailStyle.statusColor(for: model.connectionState))
                .accessibilityHidden(true)
        } else {
            Circle()
                .fill(model.isDemoMode ? TrailStyle.statusWarning : TrailStyle.statusColor(for: model.connectionState))
                .frame(width: 7.5, height: 7.5)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var footerSubtitle: some View {
        if model.isBusy {
            Text(model.pollStageMessage ?? "Polling…")
                .font(.caption)
                .foregroundStyle(TrailStyle.accent)
        } else if model.connectionState == .loading {
            Text(model.pollStageMessage ?? "Connecting…")
                .font(.caption)
                .foregroundStyle(TrailStyle.accent)
        } else if (model.isDemoMode || model.connectionState == .ready || model.connectionState == .noNewData),
                  let syncMS = model.lastSuccessfulSyncMS {
            LiveRelativeTimeText(
                timestampMS: syncMS,
                prefix: "Synced",
                font: .caption,
                color: TrailStyle.inkMuted
            )
        } else {
            Text(model.connectionState.title)
                .font(.caption)
                .foregroundStyle(footerSubtitleColor)
                .help(model.connectionState.title)
        }
    }

    private var footerTitle: String {
        if model.isDemoMode { return "Demo Mode" }
        if model.appleConnected && model.connectionState == .notConnected {
            return "Apple Find My"
        }
        if model.appleConnected {
            return "Google & Apple"
        }
        return "Google Find Hub"
    }

    private var footerSubtitleColor: Color {
        switch model.connectionState {
        case .authenticationRequired, .error, .unsupportedDevice, .rateLimited:
            TrailStyle.statusError
        case .offline, .stale:
            TrailStyle.statusWarning
        default:
            TrailStyle.inkMuted
        }
    }

    @ViewBuilder
    private var accountMenuContent: some View {
        if model.isDemoMode {
            Button {
                model.leaveDemo()
            } label: {
                Label("Exit Demo", systemImage: "rectangle.portrait.and.arrow.right")
            }

            Button {
                showingGoogleSignIn = true
            } label: {
                Label("Sign in with Google…", systemImage: "person.badge.key")
            }

            Button {
                showingAppleSignIn = true
            } label: {
                Label("Apple Find My (iPhone & AirTag)…", systemImage: "iphone")
            }

            Divider()

            advancedSignInMenu

            Button {
                openSettings()
            } label: {
                Label("Settings…", systemImage: "gearshape")
            }
        } else {
            let needsSignIn = model.connectionState == .notConnected
                || model.connectionState == .authenticationRequired

            Button {
                showingGoogleSignIn = true
            } label: {
                Label(
                    needsSignIn ? "Sign in with Google…" : "Sign in / Reconnect…",
                    systemImage: "person.badge.key"
                )
            }

            Button {
                showingAppleSignIn = true
            } label: {
                Label("Apple Find My (iPhone & AirTag)…", systemImage: "iphone")
            }

            Button {
                Task { await model.pollNow() }
            } label: {
                Label("Locate Now", systemImage: "location")
            }
            .disabled(!model.canPollNow)

            if model.connectionState == .loading || model.isBusy {
                Button {
                    model.cancelProviderOperation()
                } label: {
                    Label("Cancel Operation", systemImage: "xmark.circle")
                }
            }

            advancedSignInMenu

            Button {
                openSettings()
            } label: {
                Label("Settings…", systemImage: "gearshape")
            }

            Divider()

            Button(role: .destructive) {
                confirmingDisconnect = true
            } label: {
                Label("Disconnect Google…", systemImage: "person.crop.circle.badge.xmark")
            }
        }
    }

    private var advancedSignInMenu: some View {
        Menu {
            Button {
                importingCredentials = true
            } label: {
                Label("Import secrets.json…", systemImage: "doc.badge.plus")
            }
            Button {
                showingBrowserSetup = true
            } label: {
                Label("Choose browser / ChromeDriver…", systemImage: "globe")
            }
        } label: {
            Label("Advanced Sign-In", systemImage: "slider.horizontal.3")
        }
    }
}

// MARK: - Tracker Row

private struct TrackerSidebarRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    let device: TrackerDevice
    let latestSighting: Sighting?
    let latestLabel: String?
    let selected: Bool
    let isLocating: Bool
    let isRinging: Bool
    let isSoundBusy: Bool
    let canPlaySound: Bool
    let showNetworkTag: Bool
    let onSelect: () -> Void
    let onToggleTracking: (Bool) -> Void
    let onToggleSound: () -> Void

    @State private var hovering = false

    private var iconForeground: Color {
        if isRinging { return TrailStyle.statusError }
        if !device.trackingEnabled { return TrailStyle.inkMuted }
        return selected ? TrailStyle.accent : TrailStyle.inkSecondary
    }

    private var iconBackground: Color {
        if isRinging { return TrailStyle.statusError.opacity(0.14) }
        if selected { return TrailStyle.accent.opacity(0.15) }
        return TrailStyle.ink.opacity(0.06)
    }

    private var locationSnippet: String {
        if isRinging { return "Playing sound…" }
        if let latestLabel, !latestLabel.isEmpty { return latestLabel }
        if let latestSighting {
            if let label = latestSighting.semanticLabel, !label.isEmpty { return label }
            if latestSighting.latitude != nil, latestSighting.longitude != nil {
                return TrailFormatters.coordinate(latestSighting)
            }
        }
        return device.trackingEnabled ? "Awaiting first location" : "Polling paused"
    }

    private var timestampMS: Int64? {
        latestSighting?.effectiveTimeMS ?? device.lastIngestionMS
    }

    private var shortNetworkLabel: String {
        let lower = device.network.lowercased()
        if lower.contains("apple") || lower.contains("icloud") || lower.contains("find my") {
            return "Apple"
        }
        if lower.contains("google") || lower.contains("find hub") || lower.contains("android") {
            return "Google"
        }
        return device.network
    }

    private var indicatorColor: Color {
        isRinging ? TrailStyle.statusError : TrailStyle.accent
    }

    private var accessibilityStatus: String {
        if isRinging { return "Playing sound" }
        if isLocating { return "Locating" }
        return device.trackingEnabled ? "Auto-polling on" : "Auto-polling paused"
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                deviceBadge
                deviceCopy
            }
            .padding(.leading, 10)
            .padding(.trailing, 9)
            .padding(.vertical, 8)
            .trailRow(isSelected: selected, isHovered: hovering)
            .overlay(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(indicatorColor)
                    .frame(width: 3, height: 20)
                    .padding(.leading, 2)
                    .opacity(selected ? 1 : 0)
                    .scaleEffect(y: selected || reduceMotion ? 1 : 0.45)
                    .accessibilityHidden(true)
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(TrackerRowButtonStyle())
        .onHover { over in
            withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                hovering = over
            }
        }
        .contextMenu {
            LocateDeviceContextButton(deviceID: device.id)
            Button {
                onToggleSound()
            } label: {
                Label(
                    isSoundBusy ? "Sending…" : (isRinging ? "Stop Sound" : "Play Sound"),
                    systemImage: isSoundBusy ? "hourglass" : (isRinging ? "stop.fill" : "speaker.wave.2.fill")
                )
            }
            .disabled((!canPlaySound && !isRinging) || isSoundBusy)
            Divider()
            Button(device.trackingEnabled ? "Pause Scheduled Polling" : "Enable Scheduled Polling") {
                onToggleTracking(!device.trackingEnabled)
            }
        }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityValue(accessibilityStatus)
        .help("\(device.name) · \(device.network)")
        .animation(TrailMotion.resolved(TrailMotion.control, reduceMotion: reduceMotion), value: selected)
        .animation(TrailMotion.resolved(TrailMotion.control, reduceMotion: reduceMotion), value: isLocating)
        .animation(TrailMotion.resolved(TrailMotion.control, reduceMotion: reduceMotion), value: isRinging)
    }

    private var deviceBadge: some View {
        ZStack {
            if isRinging {
                LocatingPulse(tint: TrailStyle.statusError)
                    .id("ringing-\(device.id)")
                    .transition(.opacity)
            } else if isLocating {
                LocatingPulse(tint: TrailStyle.accent)
                    .id("polling-\(device.id)")
                    .transition(.opacity)
            }

            Circle()
                .fill(iconBackground)
                .frame(width: 32, height: 32)

            Image(systemName: TrailDeviceIcon.symbol(for: device.name, network: device.network))
                .font(.callout.weight(.medium))
                .foregroundStyle(iconForeground)

            if isRinging {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(TrailStyle.onStatusError)
                    .frame(width: 14, height: 14)
                    .background(TrailStyle.statusError, in: Circle())
                    .offset(x: 11, y: 11)
                    .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                    .accessibilityHidden(true)
            } else if !isLocating, device.trackingEnabled, let sightingMS = latestSighting?.effectiveTimeMS {
                FreshnessDot(timestampMS: sightingMS)
                    .offset(x: 11, y: 11)
                    .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 34, height: 34)
    }

    private var deviceCopy: some View {
        VStack(alignment: .leading, spacing: 2.5) {
            HStack(alignment: .center, spacing: 6) {
                Text(device.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(TrailStyle.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                if isRinging {
                    Text("Ringing")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(TrailStyle.statusError)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(TrailStyle.statusError.opacity(0.12), in: Capsule(style: .continuous))
                        .transition(.opacity)
                } else if let timestampMS {
                    LiveRelativeTimeText(
                        timestampMS: timestampMS,
                        font: .caption,
                        color: TrailStyle.inkMuted
                    )
                    .lineLimit(1)
                    .fixedSize()
                }
            }

            HStack(spacing: 4) {
                if differentiateWithoutColor && !device.trackingEnabled && !isRinging {
                    Image(systemName: "pause.circle")
                        .font(.caption)
                        .foregroundStyle(TrailStyle.inkMuted)
                        .accessibilityHidden(true)
                }
                Text(locationSnippet)
                    .font(.callout)
                    .foregroundStyle(
                        isRinging
                            ? TrailStyle.statusError
                            : (latestSighting == nil ? TrailStyle.inkMuted : TrailStyle.inkSecondary)
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)

                if showNetworkTag && !shortNetworkLabel.isEmpty {
                    Text(shortNetworkLabel)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(TrailStyle.inkMuted)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(TrailStyle.ink.opacity(0.055), in: Capsule(style: .continuous))
                }
            }
        }
    }
}

private struct TrackerRowButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.985)
            .animation(
                TrailMotion.resolved(TrailMotion.press, reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

private struct FreshnessDot: View {
    let timestampMS: Int64

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let ageSeconds = context.date.timeIntervalSince1970 - Double(timestampMS) / 1000
            Circle()
                .fill(ageSeconds < 3600 ? TrailStyle.statusSuccess : TrailStyle.statusWarning)
                .frame(width: 7, height: 7)
        }
    }
}

private struct LocateDeviceContextButton: View {
    @Environment(AppModel.self) private var model
    let deviceID: String

    private var canLocateThisDevice: Bool {
        model.networkAvailable
            && !model.isBusy
            && model.cooldownRemainingSeconds == 0
            && model.connectionState != .authenticationRequired
            && model.connectionState != .notConnected
            && model.connectionState != .loading
    }

    var body: some View {
        Button("Locate Now") {
            model.selectDeviceAndPoll(deviceID)
        }
        .disabled(!canLocateThisDevice)
    }
}

private struct LocatingPulse: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tint: Color
    @State private var pulse = false

    var body: some View {
        if reduceMotion {
            Circle()
                .stroke(tint.opacity(0.42), lineWidth: 1.5)
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
        } else {
            Circle()
                .stroke(tint, lineWidth: 1.5)
                .frame(width: 32, height: 32)
                .scaleEffect(pulse ? 1.28 : 1.0)
                .opacity(pulse ? 0 : 0.50)
                .animation(
                    pulse ? .easeOut(duration: 1.35).repeatForever(autoreverses: false) : nil,
                    value: pulse
                )
                .onAppear { pulse = true }
                .onDisappear { pulse = false }
                .onChange(of: reduceMotion) { _, reduced in
                    if reduced { pulse = false }
                }
                .accessibilityHidden(true)
        }
    }
}
