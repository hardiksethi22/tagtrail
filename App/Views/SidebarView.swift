import SwiftUI
import TagTrailCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var importingCredentials: Bool
    @Binding var showingBrowserSetup: Bool

    var body: some View {
        List(selection: Binding(
            get: { model.selectedDeviceID },
            set: { model.selectDevice($0) }
        )) {
            Section("Trackers") {
                if model.devices.isEmpty {
                    Text("No trackers found")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    ForEach(model.devices) { device in
                        TrackerSidebarRow(
                            device: device,
                            onToggleTracking: { enabled in
                                Task { await model.setTracked(enabled, deviceID: device.id) }
                            }
                        )
                        .tag(device.id)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Divider()

                HStack(spacing: 8) {
                    if model.isDemoMode {
                        Label("DEMO", systemImage: "sparkles")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.orange.opacity(0.14), in: Capsule())
                        Spacer()
                        Button("Exit Demo") { model.leaveDemo() }
                            .buttonStyle(.link)
                            .font(.caption)
                    } else {
                        Label("Google Find Hub", systemImage: "dot.radiowaves.left.and.right")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        if model.connectionState == .authenticationRequired {
                            Button("Sign In") { showingBrowserSetup = true }
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                    }
                }

                HStack(spacing: 6) {
                    ConnectionBadge(state: model.connectionState)
                    Spacer()
                    if let syncMS = model.lastSuccessfulSyncMS {
                        Text(TrailFormatters.relativeDate(syncMS))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                HStack(spacing: 8) {
                    Menu {
                        ForEach([0, 5, 15, 30, 60], id: \.self) { minutes in
                            Button {
                                Task { await model.setPollingInterval(minutes) }
                            } label: {
                                if model.pollingIntervalMinutes == minutes {
                                    Label(intervalLabel(minutes), systemImage: "checkmark")
                                } else {
                                    Text(intervalLabel(minutes))
                                }
                            }
                        }
                    } label: {
                        Label(shortIntervalLabel(model.pollingIntervalMinutes), systemImage: "clock")
                            .font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Automatic polling interval")

                    Spacer()

                    Button(action: model.startPollNow) {
                        Label(pollButtonLabel, systemImage: model.isBusy ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                            .frame(minWidth: 88)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(TrailStyle.indigo)
                    .disabled(model.isBusy || model.selectedDevice == nil || model.cooldownRemainingSeconds > 0)
                }

                if model.connectionState == .notConnected && !model.isDemoMode {
                    Button("Import Credentials…") { importingCredentials = true }
                        .controlSize(.small)
                }
            }
            .padding(12)
            .background(.bar)
        }
    }

    private var pollButtonLabel: String {
        if model.isBusy { return "Polling…" }
        if model.cooldownRemainingSeconds > 0 { return "Wait \(model.cooldownRemainingSeconds)s" }
        return "Poll Now"
    }

    private func intervalLabel(_ minutes: Int) -> String {
        minutes == 0 ? "Auto-poll Off" : "Every \(minutes) minutes"
    }

    private func shortIntervalLabel(_ minutes: Int) -> String {
        minutes == 0 ? "Manual" : "Every \(minutes)m"
    }
}

private struct TrackerSidebarRow: View {
    let device: TrackerDevice
    let onToggleTracking: (Bool) -> Void

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(device.trackingEnabled ? TrailStyle.teal.opacity(0.16) : Color.secondary.opacity(0.12))
                    .frame(width: 28, height: 28)
                Image(systemName: device.trackingEnabled ? "location.fill" : "location.slash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(device.trackingEnabled ? TrailStyle.teal : .secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Toggle("", isOn: Binding(
                get: { device.trackingEnabled },
                set: { onToggleTracking($0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .help(device.trackingEnabled ? "Scheduled polling enabled" : "Scheduled polling paused")
        }
        .padding(.vertical, 3)
    }

    private var subtitle: String {
        if let ingestion = device.lastIngestionMS {
            return "Seen \(TrailFormatters.relativeDate(ingestion))"
        }
        return device.trackingEnabled ? "Tracking active" : "Paused"
    }
}
