import SwiftUI
import UniformTypeIdentifiers

struct RootContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var importingCredentials = false
    @State private var showingBrowserSetup = false

    var body: some View {
        Group {
            if model.onboardingComplete {
                MainWorkspaceView(
                    importingCredentials: $importingCredentials,
                    showingBrowserSetup: $showingBrowserSetup
                )
            } else {
                OnboardingView(
                    importingCredentials: $importingCredentials,
                    showingBrowserSetup: $showingBrowserSetup
                )
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.onboardingComplete)
        .overlay(alignment: .top) {
            if let message = model.statusMessage, model.onboardingComplete {
                StatusBannerView(
                    message: message,
                    isError: model.statusIsError,
                    needsReconnect: model.connectionState == .authenticationRequired,
                    onReconnect: { showingBrowserSetup = true },
                    onDismiss: model.dismissStatus
                )
                .padding(.top, 12)
                .padding(.horizontal, 20)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .fileImporter(
            isPresented: $importingCredentials,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            Task {
                do {
                    try await model.importGoogleCredentialFile(at: url)
                } catch {
                    model.reportCredentialImportError(error)
                }
            }
        }
        .fileDialogMessage("Choose your upstream GoogleFindMyTools credential export (Auth/secrets.json).")
        .fileDialogConfirmationLabel("Import Credentials")
        .sheet(isPresented: $showingBrowserSetup) {
            BrowserSetupView { browser in
                model.startGoogleConnect(using: browser)
            }
        }
    }
}

private struct StatusBannerView: View {
    let message: String
    let isError: Bool
    let needsReconnect: Bool
    let onReconnect: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.red : TrailStyle.teal)
            Text(message)
                .font(.callout)
                .lineLimit(2)
            if needsReconnect {
                Button("Reconnect…", action: onReconnect)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(TrailStyle.indigo)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss status message")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(isError ? Color.red.opacity(0.35) : Color.primary.opacity(0.1), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
    }
}
