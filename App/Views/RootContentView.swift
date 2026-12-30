import SwiftUI
import UniformTypeIdentifiers

struct RootContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var importingCredentials = false
    @State private var showingGoogleSignIn = false
    @State private var showingBrowserSetup = false
    @State private var sheetTransitionTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            if model.onboardingComplete {
                MainWorkspaceView(
                    showingGoogleSignIn: $showingGoogleSignIn,
                    importingCredentials: $importingCredentials,
                    showingBrowserSetup: $showingBrowserSetup
                )
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.992)))
            } else {
                OnboardingView(
                    showingGoogleSignIn: $showingGoogleSignIn,
                    importingCredentials: $importingCredentials,
                    showingBrowserSetup: $showingBrowserSetup
                )
                .transition(.opacity)
            }
        }
        .animation(TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion), value: model.onboardingComplete)
        .overlay(alignment: .top) {
            StatusBannerHost(onReconnect: { showingGoogleSignIn = true })
                .padding(.top, 12)
                .padding(.horizontal, 24)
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
                    do {
                        try await model.importGoogleCredentialFile(at: url)
                    } catch {
                        model.reportCredentialImportError(error)
                    }
                }
            case .failure(let error):
                model.reportCredentialImportError(error)
            }
        }
        .fileDialogMessage("Choose your GoogleFindMyTools credential export (secrets.json).")
        .fileDialogConfirmationLabel("Import Credentials")
        .sheet(isPresented: $showingGoogleSignIn) {
            GoogleWebSignInView(
                onFallbackBrowser: {
                    queueSheetSwap { showingBrowserSetup = true }
                },
                onImportSecrets: {
                    queueSheetSwap { importingCredentials = true }
                },
                onComplete: { auth in
                    model.startGoogleWebConnect(auth)
                }
            )
            .environment(model)
        }
        .sheet(isPresented: $showingBrowserSetup) {
            BrowserSetupView { browser in
                model.startGoogleConnect(using: browser)
            }
        }
        .onDisappear {
            sheetTransitionTask?.cancel()
            sheetTransitionTask = nil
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
}

/// Isolated overlay host so status banner updates never propagate animations
/// or invalidations onto the NavigationSplitView / MapKit workspace.
private struct StatusBannerHost: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onReconnect: () -> Void

    private var activeID: UUID? {
        guard model.onboardingComplete, model.statusMessage != nil else { return nil }
        return model.statusID
    }

    var body: some View {
        ZStack {
            if model.onboardingComplete, let message = model.statusMessage, let statusID = model.statusID {
                StatusBannerView(
                    message: message,
                    isError: model.statusIsError,
                    needsReconnect: model.connectionState == .authenticationRequired,
                    onReconnect: onReconnect,
                    onDismiss: model.dismissStatus
                )
                .id(statusID)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .top)),
                            removal: .opacity.combined(with: .offset(y: -8))
                        )
                )
            }
        }
        .animation(TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion), value: activeID)
        .allowsHitTesting(activeID != nil)
    }
}

private struct StatusBannerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let message: String
    let isError: Bool
    let needsReconnect: Bool
    let onReconnect: () -> Void
    let onDismiss: () -> Void

    @State private var isDismissHovered = false

    private var iconColor: Color { isError ? TrailStyle.statusError : TrailStyle.accent }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                Circle()
                    .fill(iconColor.opacity(0.16))
                    .frame(width: 24, height: 24)
                Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(iconColor)
            }
            .accessibilityHidden(true)

            Text(message)
                .font(.callout.weight(.medium))
                .foregroundStyle(TrailStyle.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if needsReconnect {
                    Button("Sign In…", action: onReconnect)
                        .buttonStyle(.trailProminent)
                        .controlSize(.small)
                        .fixedSize()
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isDismissHovered ? TrailStyle.ink : TrailStyle.inkMuted)
                        .frame(width: 26, height: 26)
                        .background(
                            isDismissHovered ? TrailStyle.ink.opacity(0.08) : Color.clear,
                            in: Circle()
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { over in
                    withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                        isDismissHovered = over
                    }
                }
                .help("Dismiss message")
                .accessibilityLabel("Dismiss status message")
            }
            .fixedSize()
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .trailFloatingSurface(
            cornerRadius: 13,
            bordered: true,
            elevated: true,
            tintColor: isError ? TrailStyle.statusError : nil
        )
        .frame(maxWidth: 620)
    }
}
