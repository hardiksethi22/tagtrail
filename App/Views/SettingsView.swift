import SwiftUI
import TagTrailCore
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @State private var tab: SettingsTab = .general
    @State private var showingGoogleSignIn = false
    @State private var showingAppleSignIn = false
    @State private var importingCredentials = false
    @State private var showingBrowserSetup = false
    @State private var confirmDelete = false
    @State private var confirmDisconnect = false
    @State private var confirmRetention = false
    @State private var pendingRetention: Int?
    @State private var placeLabel = ""
    @State private var placeCoordinate = ""
    @State private var placeError: String?
    @State private var isSavingPlace = false
    @State private var sheetTransitionTask: Task<Void, Never>?

    private static let scrollTopAnchor = "settings-scroll-top"

    private enum SettingsTab: String, CaseIterable, Identifiable {
        case general = "General"
        case trackers = "Trackers"
        case alertsAndHistory = "Alerts & History"
        case privacy = "Privacy"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .general: "person.crop.circle"
            case .trackers: "location.viewfinder"
            case .alertsAndHistory: "bell.badge"
            case .privacy: "hand.raised"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            tabBar
            TrailHairline()

            VStack(spacing: 0) {
                if let message = model.statusMessage {
                    statusStrip(message)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .move(edge: .top))
                        )
                }
            }
            .clipped()
            .animation(TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion), value: model.statusMessage)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: 0)
                            .id(Self.scrollTopAnchor)

                        Group {
                            switch tab {
                            case .general: generalTab
                            case .trackers: trackersTab
                            case .alertsAndHistory: alertsAndHistoryTab
                            case .privacy: privacyTab
                            }
                        }
                        .id(tab)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .asymmetric(
                                    insertion: .opacity.combined(with: .offset(y: 6)),
                                    removal: .opacity
                                )
                        )
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.automatic)
                .onChange(of: tab) { _, _ in
                    proxy.scrollTo(Self.scrollTopAnchor, anchor: .top)
                }
            }
        }
        .frame(width: 680, height: 580)
        .background(TrailStyle.canvas)
        .onDisappear {
            sheetTransitionTask?.cancel()
            sheetTransitionTask = nil
        }
        .fileImporter(
            isPresented: $importingCredentials,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    do { try await model.importGoogleCredentialFile(at: url) }
                    catch { model.reportCredentialImportError(error) }
                }
            case .failure(let error):
                model.reportCredentialImportError(error)
            }
        }
        .sheet(isPresented: $showingGoogleSignIn) {
            GoogleWebSignInView(
                onFallbackBrowser: {
                    queueSheetSwap { showingBrowserSetup = true }
                },
                onImportSecrets: {
                    queueSheetSwap { importingCredentials = true }
                },
                onComplete: { auth in model.startGoogleWebConnect(auth) }
            )
            .environment(model)
        }
        .sheet(isPresented: $showingAppleSignIn) {
            AppleSignInView()
                .environment(model)
        }
        .sheet(isPresented: $showingBrowserSetup) {
            BrowserSetupView { browser in model.startGoogleConnect(using: browser) }
        }
        .confirmationDialog("Delete this tracker's retained history?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete History", role: .destructive) { Task { await model.deleteHistory() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently removes local sightings for the selected tracker. Credentials are unchanged.")
        }
        .confirmationDialog("Disconnect Google?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { Task { await model.disconnectGoogle() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved Google credentials will be removed from the encrypted local credential file on this Mac. Local history stays until you delete it separately.")
        }
        .confirmationDialog("Change history retention?", isPresented: $confirmRetention, titleVisibility: .visible) {
            Button("Apply Retention", role: .destructive) {
                if let pendingRetention { Task { await model.setRetention(pendingRetention) } }
                pendingRetention = nil
            }
            Button("Cancel", role: .cancel) { pendingRetention = nil }
        } message: {
            Text("Shortening retention permanently removes older observations. Choosing Forever disables automatic pruning.")
        }
    }

    private func queueSheetSwap(_ action: @escaping @MainActor () -> Void) {
        sheetTransitionTask?.cancel()
        sheetTransitionTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            action()
            sheetTransitionTask = nil
        }
    }

    // MARK: Header & Navigation

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            TrailBadge(size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("TagTrail Settings")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(TrailStyle.ink)
                Text(model.modeLabel)
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkMuted)
            }
            Spacer(minLength: 0)
            Button("Done") { dismiss() }
                .buttonStyle(.trailSecondary)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .background(TrailStyle.surface)
    }

    private var tabBar: some View {
        SettingsPillSelector(
            selection: $tab,
            options: SettingsTab.allCases,
            title: { $0.rawValue },
            symbol: { $0.symbol },
            fillsWidth: true,
            selectionAnimation: TrailMotion.fade,
            reduceMotion: reduceMotion
        )
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .background(TrailStyle.surface)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings sections")
    }

    // MARK: General

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            CalmCard(title: "Account", systemImage: "person.crop.circle") {
                VStack(alignment: .leading, spacing: 14) {
                    accountStatusBanner

                    if model.isDemoMode {
                        HStack(spacing: 8) {
                            Button("Sign in with Google…") { showingGoogleSignIn = true }
                                .buttonStyle(.trailProminent)
                            Button("Exit Demo") { model.leaveDemo() }
                                .buttonStyle(.trailSecondary)
                            accountMoreMenu(includeDisconnect: false)
                            Spacer(minLength: 0)
                        }
                    } else {
                        HStack(spacing: 8) {
                            Button("Sign in with Google…") { showingGoogleSignIn = true }
                                .buttonStyle(.trailProminent)
                                .disabled(model.isBusy || model.connectionState == .loading)
                            Button("Reconnect", action: model.reconnectGoogle)
                                .buttonStyle(.trailSecondary)
                                .disabled(!model.onboardingComplete || model.isBusy || model.connectionState == .loading)
                            accountMoreMenu(includeDisconnect: model.onboardingComplete)
                            Spacer(minLength: 0)
                        }
                    }

                    VStack(spacing: 0) {
                        if model.connectionState == .loading {
                            loadingPanel
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .opacity.combined(with: .offset(y: -4))
                                )
                        }
                    }
                    .clipped()
                    .animation(TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion), value: model.connectionState == .loading)

                    TrailHairline()

                    Text("Credentials are stored locally in an encrypted owner-only file (0600, AES-256-GCM) with no macOS Keychain prompts.")
                        .font(.subheadline)
                        .foregroundStyle(TrailStyle.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            CalmCard(title: "Apple Find My", systemImage: "iphone") {
                VStack(alignment: .leading, spacing: 14) {
                    appleAccountStatusBanner

                    HStack(spacing: 8) {
                        Button("Manage Apple Find My…") { showingAppleSignIn = true }
                            .buttonStyle(.trailSecondary)
                            .fixedSize()
                        Spacer(minLength: 0)
                    }

                    TrailHairline()

                    Text("Google Find Hub covers both trackers and Android phones. Apple session tokens and AirTag keyfiles are encrypted locally (0600).")
                        .font(.subheadline)
                        .foregroundStyle(TrailStyle.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            CalmCard(title: "Passkeys & Alternate Sign-In", systemImage: "key.fill") {
                Text("In-app sign-in supports password & 2FA. For passkey or hardware-key accounts, import a secrets.json export instead.")
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button("Import secrets.json…") { importingCredentials = true }
                        .buttonStyle(.trailSecondary)
                        .controlSize(.small)
                        .fixedSize()
                    Button("Choose Browser…") { showingBrowserSetup = true }
                        .buttonStyle(.trailGhost)
                        .controlSize(.small)
                        .fixedSize()
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var accountStatusBanner: some View {
        let color = TrailStyle.statusColor(for: model.connectionState)
        let title: String = model.isDemoMode ? "Demo Workspace Active" : model.connectionState.title
        let subtitle: String = if model.isDemoMode {
            "Uses a separate synthetic database and never contacts Google."
        } else if model.onboardingComplete {
            model.modeLabel
        } else {
            "Sign in with your Google account to sync Find Hub trackers locally."
        }

        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill((model.isDemoMode ? TrailStyle.accent : color).opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: model.isDemoMode ? "sparkles" : TrailStyle.statusSymbol(for: model.connectionState))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(model.isDemoMode ? TrailStyle.accent : color)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(TrailStyle.ink)
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .background(TrailStyle.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var appleAccountStatusBanner: some View {
        let accessoryCount = model.appleAccessoryNames.count
        let accessoryLabel = "\(accessoryCount) AirTag\(accessoryCount == 1 ? "" : "s") imported"
        let title = model.appleConnected ? "iCloud Connected" : "Not Connected"
        let subtitle: String = {
            if model.appleConnected {
                let emailLabel = model.appleAccountEmail.isEmpty ? "iCloud Find My active" : model.appleAccountEmail
                return accessoryCount > 0 ? "\(emailLabel) · \(accessoryLabel)" : emailLabel
            } else if accessoryCount > 0 {
                return "\(accessoryLabel) · iCloud not connected"
            } else {
                return "Connect iCloud for iPhone, iPad, Mac & Watch, or import AirTag keyfiles."
            }
        }()
        let statusColor = model.appleConnected ? TrailStyle.statusSuccess : TrailStyle.inkMuted

        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(statusColor.opacity(0.14))
                    .frame(width: 34, height: 34)
                if differentiateWithoutColor {
                    Image(systemName: model.appleConnected ? "checkmark.circle.fill" : "circle.dashed")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(statusColor)
                } else {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8.5, height: 8.5)
                }
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(TrailStyle.ink)
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .background(TrailStyle.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func accountMoreMenu(includeDisconnect: Bool) -> some View {
        Menu {
            Button("Import secrets.json…") { importingCredentials = true }
            Button("Choose browser / ChromeDriver…") { showingBrowserSetup = true }
            if includeDisconnect {
                Divider()
                Button("Disconnect Google…", role: .destructive) { confirmDisconnect = true }
                    .disabled(model.isBusy)
            }
        } label: {
            TrailEllipsisButtonLabel(size: 30, surfaceFilled: true)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More account actions")
        .accessibilityLabel("More account actions")
    }

    // MARK: Trackers

    private var trackersTab: some View {
        CalmCard(title: "Discovered Trackers", systemImage: "location.viewfinder") {
            Text("Enable scheduled polling for the trackers you want checked automatically while TagTrail is running.")
                .font(.callout)
                .foregroundStyle(TrailStyle.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.devices.isEmpty {
                HStack(spacing: 14) {
                    EmptyStateIllustration(systemImage: "location.viewfinder", size: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("No trackers discovered yet")
                            .font(.body.weight(.medium))
                            .foregroundStyle(TrailStyle.ink)
                        Text("Connect Google or open Demo mode from the main window to see trackers here.")
                            .font(.callout)
                            .foregroundStyle(TrailStyle.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(model.devices.enumerated()), id: \.element.id) { index, device in
                        if index > 0 {
                            TrailHairline()
                                .padding(.leading, 52)
                        }
                        SettingsTrackerRow(
                            device: device,
                            isRinging: model.ringingDeviceID == device.id,
                            isSoundBusy: model.soundBusyDeviceID == device.id,
                            canPlaySound: model.canPlaySound,
                            onToggleSound: {
                                let isRinging = model.ringingDeviceID == device.id
                                Task {
                                    if isRinging {
                                        await model.stopSound(deviceID: device.id)
                                    } else {
                                        await model.startSound(deviceID: device.id)
                                    }
                                }
                            },
                            onSetTracked: { value in
                                Task { await model.setTracked(value, deviceID: device.id) }
                            }
                        )
                    }
                }

                TrailHairline()

                Text("Scheduled polling checks only enabled trackers sequentially with a 60-second account cooldown while TagTrail is running.")
                    .font(.subheadline)
                    .foregroundStyle(TrailStyle.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Alerts & History

    private var alertsAndHistoryTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            CalmCard(title: "Movement Alerts", systemImage: "bell.badge") {
                Text("Receive macOS notifications when an enabled tracker shows repeated movement between syncs.")
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle("Notify on continuous movement", isOn: Binding(
                    get: { model.movementAlertsEnabled },
                    set: { value in Task { await model.setMovementAlertsEnabled(value) } }
                ))
                .toggleStyle(.switch)

                VStack(spacing: 0) {
                    if model.movementAlertsEnabled {
                        HStack(spacing: 12) {
                            Text("Sensitivity")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(TrailStyle.ink)
                            Spacer(minLength: 12)
                            SettingsPillSelector(
                                selection: Binding(
                                    get: { model.movementSensitivity },
                                    set: { value in Task { await model.setMovementSensitivity(value) } }
                                ),
                                options: MovementAlertSensitivity.allCases,
                                title: { $0.label },
                                fillsWidth: false,
                                selectionAnimation: TrailMotion.control,
                                reduceMotion: reduceMotion
                            )
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("Movement alert sensitivity")
                        }
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .offset(y: -4))
                        )
                    }
                }
                .clipped()
                .animation(TrailMotion.resolved(TrailMotion.control, reduceMotion: reduceMotion), value: model.movementAlertsEnabled)

                TrailHairline()

                HStack(spacing: 12) {
                    Button("Send Test Alert") {
                        model.sendTestMovementNotification()
                    }
                    .buttonStyle(.trailSecondary)
                    .fixedSize()

                    Text("Alerts trigger while TagTrail is running and observes repeated movement.")
                        .font(.subheadline)
                        .foregroundStyle(TrailStyle.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            CalmCard(title: "Polling & Display", systemImage: "arrow.clockwise") {
                Text("Control how often TagTrail checks Google Find Hub and how dense sightings appear in the timeline.")
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    Text("Polling interval")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(TrailStyle.ink)
                    Spacer(minLength: 12)
                    Picker("Polling interval", selection: Binding(
                        get: { model.pollingIntervalMinutes },
                        set: { value in Task { await model.setPollingInterval(value) } }
                    )) {
                        Text("Off (manual only)").tag(0)
                        Text("Every 5 minutes").tag(5)
                        Text("Every 15 minutes").tag(15)
                        Text("Every 30 minutes").tag(30)
                        Text("Every 60 minutes").tag(60)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: 210)
                    .accessibilityLabel("Polling interval")
                }

                TrailHairline()

                Toggle("Group nearby sightings in timeline", isOn: Binding(
                    get: { model.simplified },
                    set: { value in Task { await model.setSimplified(value) } }
                ))
                .toggleStyle(.switch)

                Text("Raw observations are always preserved in SQLite and exported unchanged in CSV.")
                    .font(.subheadline)
                    .foregroundStyle(TrailStyle.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            CalmCard(title: "Retention & Cleanup", systemImage: "clock.badge.checkmark") {
                Text("Choose how long sightings stay in the local SQLite database on this Mac.")
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    Text("Keep local history for")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(TrailStyle.ink)
                    Spacer(minLength: 12)
                    Picker("Keep local history for", selection: Binding(
                        get: { model.retentionDays },
                        set: { value in
                            guard value != model.retentionDays else { return }
                            pendingRetention = value
                            if AppModel.requiresRetentionConfirmation(newDays: value, currentDays: model.retentionDays) {
                                confirmRetention = true
                            } else {
                                Task { await model.setRetention(value) }
                            }
                        }
                    )) {
                        Text("30 days").tag(30)
                        Text("90 days").tag(90)
                        Text("365 days").tag(365)
                        Text("Forever").tag(0)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: 150)
                    .accessibilityLabel("Keep local history for")

                    Button("Delete History…", role: .destructive) {
                        confirmDelete = true
                    }
                    .buttonStyle(.trailSecondary)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(model.selectedDevice == nil)
                }

                Text("Shortening retention prompts for confirmation before pruning older sightings.")
                    .font(.subheadline)
                    .foregroundStyle(TrailStyle.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Privacy

    private var privacyTab: some View {
        let trimmedLabel = placeLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedCoord = Self.parseCoordinate(placeCoordinate)
        let showsCoordHint = !placeCoordinate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && parsedCoord == nil
        let canSavePlace = model.selectedDevice != nil && !trimmedLabel.isEmpty && parsedCoord != nil && !isSavingPlace

        return VStack(alignment: .leading, spacing: 14) {
            CalmCard(title: "Reverse Geocoding", systemImage: "hand.raised") {
                Text("Control whether TagTrail converts raw coordinates into street addresses.")
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle("Reverse geocode live reports via Apple Maps", isOn: Binding(
                    get: { model.isGeocodingEnabled },
                    set: { value in Task { await model.setGeocodingEnabled(value) } }
                ))
                .toggleStyle(.switch)

                Text("When enabled, report coordinates are sent to Apple's geocoding service and cached locally. Map tiles come from Apple Maps. No Mac Location or Bluetooth permission is requested.")
                    .font(.subheadline)
                    .foregroundStyle(TrailStyle.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            CalmCard(title: "Semantic Places", systemImage: "mappin.and.ellipse") {
                Text("Map semantic labels (like “Home” or “Office”) to approximate coordinates without modifying raw reports.")
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if model.semanticPlaces.isEmpty {
                    HStack(spacing: 12) {
                        EmptyStateIllustration(systemImage: "mappin.and.ellipse", tint: TrailStyle.landmark, size: 17)
                        Text("No mapped places yet. Inspect a semantic sighting in the history drawer or add one below.")
                            .font(.callout)
                            .foregroundStyle(TrailStyle.inkMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(model.semanticPlaces.enumerated()), id: \.element.id) { index, place in
                            if index > 0 {
                                TrailHairline()
                                    .padding(.leading, 52)
                            }
                            SettingsSemanticPlaceRow(place: place) {
                                Task { await model.deleteSemanticPlace(id: place.id) }
                            }
                        }
                    }
                }

                TrailHairline()

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("Place label", text: $placeLabel, prompt: Text("Home"))
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 140, maxWidth: 190)
                            .onChange(of: placeLabel) { _, _ in placeError = nil }
                        TextField("Lat, lon", text: $placeCoordinate, prompt: Text("37.7749, -122.4194"))
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospacedDigit())
                            .frame(minWidth: 180, maxWidth: .infinity)
                            .onChange(of: placeCoordinate) { _, _ in placeError = nil }
                        Button {
                            guard let coord = parsedCoord else {
                                placeError = "Enter a valid latitude, longitude pair."
                                return
                            }
                            savePlace(label: trimmedLabel, rawCoordinate: placeCoordinate, coordinate: coord)
                        } label: {
                            HStack(spacing: 5) {
                                if isSavingPlace {
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                                Text(isSavingPlace ? "Saving…" : "Save")
                            }
                            .frame(minWidth: 66)
                        }
                        .buttonStyle(.trailProminent)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(!canSavePlace)
                    }

                    Group {
                        if showsCoordHint {
                            Text("Enter latitude (-90 to 90) and longitude (-180 to 180) separated by a comma.")
                                .font(.subheadline)
                                .foregroundStyle(TrailStyle.statusError)
                                .transition(.opacity)
                        } else if let placeError {
                            Label(placeError, systemImage: "exclamationmark.circle.fill")
                                .font(.callout)
                                .foregroundStyle(TrailStyle.statusError)
                                .transition(.opacity)
                        } else if model.selectedDevice == nil {
                            Text("Select a tracker in the main window to add semantic place mappings.")
                                .font(.subheadline)
                                .foregroundStyle(TrailStyle.inkMuted)
                                .transition(.opacity)
                        }
                    }
                    .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: showsCoordHint)
                    .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: placeError)
                }
            }
        }
    }

    private func savePlace(label: String, rawCoordinate: String, coordinate: (Double, Double)) {
        isSavingPlace = true
        placeError = nil
        let previousStatus = model.statusMessage
        Task {
            await model.saveSemanticPlace(label: label, coordinate: rawCoordinate)
            isSavingPlace = false
            let persisted = model.semanticPlaces.contains {
                $0.label.caseInsensitiveCompare(label) == .orderedSame
                    && abs($0.latitude - coordinate.0) < 1e-6
                    && abs($0.longitude - coordinate.1) < 1e-6
            }
            let reportedNewError = model.statusIsError && model.statusMessage != previousStatus
            if persisted && !reportedNewError {
                placeLabel = ""
                placeCoordinate = ""
            } else {
                placeError = reportedNewError
                    ? (model.statusMessage ?? "Could not save mapped place.")
                    : "Could not verify saved place. Check the label and coordinates."
            }
        }
    }

    // MARK: Helpers

    private var loadingPanel: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(model.pollStageMessage ?? "Waiting for Google sign-in…")
                .font(.callout)
                .foregroundStyle(TrailStyle.ink)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("Cancel", action: model.cancelProviderOperation)
                .buttonStyle(.trailSecondary)
                .controlSize(.small)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(TrailStyle.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func statusStrip(_ message: String) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: model.statusIsError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .font(.callout)
                    .foregroundStyle(model.statusIsError ? TrailStyle.statusError : TrailStyle.accent)
                    .accessibilityHidden(true)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(model.statusIsError ? TrailStyle.statusError : TrailStyle.inkSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(action: model.dismissStatus) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.trailIcon)
                .accessibilityLabel("Dismiss status message")
            }
            .padding(.leading, 20)
            .padding(.trailing, 12)
            .padding(.vertical, 7)
            .background(model.statusIsError ? TrailStyle.statusError.opacity(0.09) : TrailStyle.accentSoft)

            TrailHairline()
        }
    }

    private static func parseCoordinate(_ string: String) -> (Double, Double)? {
        let values = string.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard values.count == 2,
              values[0].isFinite, values[1].isFinite,
              (-90...90).contains(values[0]),
              (-180...180).contains(values[1]) else {
            return nil
        }
        return (values[0], values[1])
    }
}

// MARK: - Survey Atlas Settings Controls

private struct SettingsPillSelector<Option: Identifiable & Hashable>: View {
    @Binding var selection: Option
    let options: [Option]
    let title: (Option) -> String
    var symbol: ((Option) -> String)? = nil
    var fillsWidth: Bool = true
    var selectionAnimation: Animation = TrailMotion.control
    let reduceMotion: Bool

    @Namespace private var activeIndicator
    @State private var hoveredID: Option.ID?

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options) { option in
                let isSelected = selection == option
                let isHovered = hoveredID == option.id

                Button {
                    if reduceMotion {
                        selection = option
                    } else {
                        withAnimation(selectionAnimation) {
                            selection = option
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if let symbol {
                            Image(systemName: symbol(option))
                                .font(.subheadline.weight(.medium))
                                .accessibilityHidden(true)
                        }
                        Text(title(option))
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(
                        isSelected
                            ? TrailStyle.accent
                            : (isHovered ? TrailStyle.ink : TrailStyle.inkSecondary)
                    )
                    .padding(.horizontal, fillsWidth ? 10 : 12)
                    .padding(.vertical, 6)
                    .frame(maxWidth: fillsWidth ? .infinity : nil)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(TrailStyle.surface)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(TrailStyle.accentBorder, lineWidth: 1)
                                }
                                .matchedGeometryEffect(id: "active-pill", in: activeIndicator)
                        } else if isHovered {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(TrailStyle.surface.opacity(0.55))
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                        hoveredID = hovering ? option.id : (hoveredID == option.id ? nil : hoveredID)
                    }
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(TrailStyle.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct SettingsTrackerRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let device: TrackerDevice
    let isRinging: Bool
    let isSoundBusy: Bool
    let canPlaySound: Bool
    let onToggleSound: () -> Void
    let onSetTracked: (Bool) -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(
                        isRinging
                            ? TrailStyle.statusError.opacity(0.14)
                            : (device.trackingEnabled ? TrailStyle.accentSoft : TrailStyle.surfaceSubtle)
                    )
                    .frame(width: 32, height: 32)
                Image(systemName: isRinging ? "speaker.wave.2.fill" : TrailDeviceIcon.symbol(for: device.name, network: device.network))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(
                        isRinging
                            ? TrailStyle.statusError
                            : (device.trackingEnabled ? TrailStyle.accent : TrailStyle.inkMuted)
                    )
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(TrailStyle.ink)
                HStack(spacing: 6) {
                    Text(device.network)
                    if let sync = device.lastSuccessMS {
                        LiveRelativeTimeText(
                            timestampMS: sync,
                            prefix: "· Synced",
                            font: .subheadline,
                            color: TrailStyle.inkMuted,
                            monospacedDigits: true
                        )
                    } else if let ingested = device.lastIngestionMS {
                        LiveRelativeTimeText(
                            timestampMS: ingested,
                            prefix: "· Sighting",
                            font: .subheadline,
                            color: TrailStyle.inkMuted,
                            monospacedDigits: true
                        )
                    }
                }
                .font(.subheadline)
                .foregroundStyle(TrailStyle.inkMuted)
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button(role: isRinging ? .destructive : nil, action: onToggleSound) {
                HStack(spacing: 5) {
                    if isSoundBusy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: isRinging ? "stop.fill" : "speaker.wave.2.fill")
                    }
                    Text(isRinging ? "Stop" : "Sound")
                }
                .font(.callout.weight(.medium))
                .frame(minWidth: 66)
            }
            .buttonStyle(.trailSecondary)
            .controlSize(.small)
            .disabled((!canPlaySound && !isRinging) || isSoundBusy)
            .help(isRinging ? "Stop sound on \(device.name)" : "Play sound on \(device.name)")

            Toggle("Auto-poll \(device.name)", isOn: Binding(
                get: { device.trackingEnabled },
                set: onSetTracked
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .help(device.trackingEnabled ? "Scheduled polling enabled" : "Scheduled polling paused")
            .accessibilityLabel("Enable scheduled polling for \(device.name)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .background(
            isHovered ? TrailStyle.surfaceSubtle : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .onHover { hovering in
            withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
    }
}

private struct SettingsSemanticPlaceRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let place: SemanticPlace
    let onRemove: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(TrailStyle.landmarkSoft)
                    .frame(width: 32, height: 32)
                Image(systemName: "mappin")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(TrailStyle.landmark)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(place.label)
                    .font(.body.weight(.medium))
                    .foregroundStyle(TrailStyle.ink)
                Text(TrailFormatters.coordinate(latitude: place.latitude, longitude: place.longitude))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(TrailStyle.inkSecondary)
            }

            Spacer(minLength: 0)

            Button("Remove", role: .destructive, action: onRemove)
                .buttonStyle(.trailSecondary)
                .controlSize(.small)
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(
            isHovered ? TrailStyle.surfaceSubtle : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .onHover { hovering in
            withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
    }
}
