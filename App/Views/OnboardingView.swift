import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Binding var importingCredentials: Bool
    @Binding var showingBrowserSetup: Bool
    @State private var showingPrivacyInfo = false

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            HStack(spacing: 40) {
                brandColumn
                    .frame(maxWidth: 340, alignment: .leading)

                Divider()
                    .frame(height: 300)

                actionColumn
                    .frame(width: 340)
            }
            .padding(44)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(.separator, lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.12), radius: 24, y: 10)
            .padding(32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert("Privacy & Integration Scope", isPresented: $showingPrivacyInfo) {
            Button("Got it", role: .cancel) {}
        } message: {
            Text(
                "TagTrail records available reports from an unofficial Google Find Hub integration while your Mac is awake and connected—not continuous GPS. Account credentials live in macOS Keychain; location history stays in local SQLite. MapKit tiles contact Apple, and optional reverse geocoding sends report coordinates to Apple only when enabled."
            )
        }
    }

    private var brandColumn: some View {
        VStack(alignment: .leading, spacing: 20) {
            TrailBadge(size: 64)

            VStack(alignment: .leading, spacing: 8) {
                Text("TagTrail")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                Text("A private breadcrumb history of the sightings your Find Hub trackers make available.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 10) {
                GuaranteeRow(
                    symbol: "lock.shield",
                    text: "Credentials stay in macOS Keychain; history stays in local SQLite."
                )
                GuaranteeRow(
                    symbol: "clock.arrow.2.circlepath",
                    text: "Records available network sightings over time—not continuous GPS."
                )
                GuaranteeRow(
                    symbol: "person.badge.shield.checkmark",
                    text: "Unofficial Google Find Hub client. Use only with authorized trackers."
                )
            }

            Button("Privacy and limitations…") {
                showingPrivacyInfo = true
            }
            .buttonStyle(.link)
            .font(.callout)
        }
    }

    private var actionColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Get Started")
                .font(.title3.weight(.semibold))

            Button {
                Task { await model.enterDemo() }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Try Demo Workspace", systemImage: "map.fill")
                        .font(.headline)
                    Text("Explore synthetic tracker trails offline with no Google account.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(TrailStyle.indigo)
            .keyboardShortcut(.defaultAction)

            Divider()
                .padding(.vertical, 4)

            Text("Connect Live Account")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)

            Button {
                showingBrowserSetup = true
            } label: {
                Label("Sign in with Google…", systemImage: "person.badge.key")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .help("Opens a visible Chromium window with a matching ChromeDriver for Google sign-in.")

            Button {
                importingCredentials = true
            } label: {
                Label("Import Credential Export…", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .help("Select your upstream Auth/secrets.json export file.")

            if model.connectionState == .loading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for Google sign-in…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel", action: model.cancelProviderOperation)
                        .controlSize(.small)
                }
                .padding(10)
                .background(.quinary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let status = model.statusMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: model.statusIsError ? "exclamationmark.circle.fill" : "info.circle.fill")
                        .foregroundStyle(model.statusIsError ? .red : .secondary)
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(model.statusIsError ? .red : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(action: model.dismissStatus) {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
                .background((model.statusIsError ? Color.red : Color.secondary).opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }
}

private struct GuaranteeRow: View {
    let symbol: String
    let text: String

    var body: some View {
        Label {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(TrailStyle.teal)
                .frame(width: 16)
        }
    }
}
