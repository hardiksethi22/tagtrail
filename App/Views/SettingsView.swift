import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var importingCredentials = false
    @State private var showingBrowserSetup = false
    @State private var confirmDelete = false
    @State private var confirmDisconnect = false
    @State private var confirmRetention = false
    @State private var pendingRetention: Int?
    @State private var placeLabel = ""
    @State private var placeCoordinate = ""

    var body: some View {
        TabView {
            connectionTab
                .tabItem { Label("Connection", systemImage: "person.crop.circle") }

            trackersTab
                .tabItem { Label("Trackers", systemImage: "location.viewfinder") }

            pollingAndHistoryTab
                .tabItem { Label("History & Sync", systemImage: "clock.arrow.circlepath") }

            privacyAndPlacesTab
                .tabItem { Label("Privacy & Places", systemImage: "hand.raised") }
        }
        .frame(width: 580, height: 500)
        .fileImporter(isPresented: $importingCredentials, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            Task {
                do { try await model.importGoogleCredentialFile(at: url) }
                catch { model.reportCredentialImportError(error) }
            }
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
            Text("Saved Google credentials will be removed from Keychain. Local history stays on this Mac until separately deleted.")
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

    private var connectionTab: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    TrailBadge(size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.modeLabel).font(.headline)
                        ConnectionBadge(state: model.connectionState)
                    }
                    Spacer()
                }
                .padding(.vertical, 2)

                if model.isDemoMode {
                    Text("Demo mode uses a separate synthetic database (`demo.sqlite`) and never contacts Google.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Exit Demo") { model.leaveDemo() }
                        Button("Sign in with Google…") { showingBrowserSetup = true }
                        Button("Import Credential Export…") { importingCredentials = true }
                    }
                } else {
                    HStack(spacing: 10) {
                        Button("Reconnect Saved Credentials", action: model.reconnectGoogle)
                            .disabled(!model.onboardingComplete)
                        Button("Sign in with Google…") { showingBrowserSetup = true }
                        Button("Import Export…") { importingCredentials = true }
                    }
                    if model.onboardingComplete {
                        Button("Disconnect Google…", role: .destructive) { confirmDisconnect = true }
                    }
                    Text("Imported exports stay untouched at their original location; delete or protect them manually.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if model.connectionState == .loading {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Waiting for Google sign-in…").font(.caption)
                        Spacer()
                        Button("Cancel", action: model.cancelProviderOperation)
                    }
                }
            } header: {
                Text("Account & Mode")
            }

            if let message = model.statusMessage {
                Section("Latest Status") {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(model.statusIsError ? .red : .secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var trackersTab: some View {
        Form {
            Section {
                if model.devices.isEmpty {
                    Text("No trackers discovered yet. Connect Google or start Demo mode from the main window.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.devices) { device in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(device.name)
                                    .font(.body.weight(.medium))
                                HStack(spacing: 8) {
                                    Text(device.network)
                                    if let sync = device.lastSuccessMS {
                                        Text("· Synced \(TrailFormatters.relativeDate(sync))")
                                    }
                                    if let ingested = device.lastIngestionMS {
                                        Text("· Last report \(TrailFormatters.relativeDate(ingested))")
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { device.trackingEnabled },
                                set: { value in Task { await model.setTracked(value, deviceID: device.id) } }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                    }
                }
            } header: {
                Text("Discovered Trackers")
            } footer: {
                Text("Scheduled polling checks only enabled trackers sequentially with a 60-second account pacing cooldown while TagTrail is running.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var pollingAndHistoryTab: some View {
        Form {
            Section("Automatic Polling") {
                Picker("Interval", selection: Binding(
                    get: { model.pollingIntervalMinutes },
                    set: { value in Task { await model.setPollingInterval(value) } }
                )) {
                    Text("Off (manual only)").tag(0)
                    Text("Every 5 minutes").tag(5)
                    Text("Every 15 minutes").tag(15)
                    Text("Every 30 minutes").tag(30)
                    Text("Every 60 minutes").tag(60)
                }
                Toggle("Group nearby sightings (Simplified display)", isOn: Binding(
                    get: { model.simplified },
                    set: { value in Task { await model.setSimplified(value) } }
                ))
                Text("All valid unique observations remain saved in SQLite. Simplification only groups nearby readings in the timeline; CSV exports always include raw records.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Retention & Cleanup") {
                Picker("Keep local history for", selection: Binding(
                    get: { model.retentionDays },
                    set: { value in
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

                Button("Delete Selected Tracker History…", role: .destructive) {
                    confirmDelete = true
                }
                .disabled(model.selectedDevice == nil)
            }
        }
        .formStyle(.grouped)
    }

    private var privacyAndPlacesTab: some View {
        Form {
            Section("Reverse Geocoding & Privacy") {
                Toggle("Reverse geocode live reports via Apple", isOn: Binding(
                    get: { model.isGeocodingEnabled },
                    set: { value in Task { await model.setGeocodingEnabled(value) } }
                ))
                Text("When enabled, report coordinates are sent to Apple's geocoding service and cached locally. Map tiles are fetched from Apple Maps. No Mac Location or Bluetooth permission is requested.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Credentials are protected by Keychain. Local SQLite history is not application-level encrypted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Semantic Place Mappings") {
                Text("Map semantic labels (like \"Home\" or \"Office\") to approximate coordinates for map context without changing raw reports.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(model.semanticPlaces) { place in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(place.label).font(.subheadline.weight(.medium))
                            Text(TrailFormatters.coordinate(latitude: place.latitude, longitude: place.longitude))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove", role: .destructive) {
                            Task { await model.deleteSemanticPlace(id: place.id) }
                        }
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 8) {
                    TextField("Place label", text: $placeLabel, prompt: Text("Home"))
                    TextField("Lat, lon", text: $placeCoordinate, prompt: Text("37.7749, -122.4194"))
                    Button("Save") {
                        let label = placeLabel
                        let coord = placeCoordinate
                        Task {
                            await model.saveSemanticPlace(label: label, coordinate: coord)
                            if !model.statusIsError {
                                placeLabel = ""
                                placeCoordinate = ""
                            }
                        }
                    }
                    .disabled(
                        model.selectedDevice == nil
                            || placeLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || placeCoordinate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
        .formStyle(.grouped)
    }
}
