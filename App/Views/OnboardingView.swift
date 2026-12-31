import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Binding var showingGoogleSignIn: Bool
    @Binding var importingCredentials: Bool
    @Binding var showingBrowserSetup: Bool

    @State private var showingPrivacyInfo = false
    @State private var showingMoreOptions = false
    @State private var showingAppleSignIn = false
    @State private var isEnteringDemo = false

    var body: some View {
        ZStack {
            surveyAtlasBackdrop

            GeometryReader { proxy in
                ScrollView {
                    HStack(alignment: .center, spacing: 56) {
                        brandColumn
                            .frame(maxWidth: 420, alignment: .leading)
                        actionColumn
                            .frame(maxWidth: 380, alignment: .leading)
                    }
                    .frame(maxWidth: 880)
                    .padding(.horizontal, 48)
                    .padding(.vertical, 44)
                    .frame(minWidth: proxy.size.width, minHeight: proxy.size.height)
                }
                .scrollIndicators(.automatic)
            }
        }
        .background(TrailStyle.canvas)
        .sheet(isPresented: $showingAppleSignIn) {
            AppleSignInView()
                .environment(model)
        }
        .alert("Privacy & Integration Scope", isPresented: $showingPrivacyInfo) {
            Button("Done", role: .cancel) {}
        } message: {
            Text(
                "TagTrail records reports from an unofficial Google Find Hub integration while your Mac is awake and connected — not continuous GPS. Credentials are stored locally in an encrypted owner-only file (0600, AES-256-GCM) with no macOS Keychain prompts; location history stays in local SQLite. Map tiles come from Apple Maps, and optional reverse geocoding sends report coordinates to Apple only when enabled. Use only with trackers you are authorized to track."
            )
        }
    }

    // MARK: Atmospheric Backdrop

    private var surveyAtlasBackdrop: some View {
        let isDark = colorScheme == .dark
        return ZStack {
            RadialGradient(
                colors: [
                    TrailStyle.accentSoft.opacity(isDark ? 0.34 : 0.50),
                    Color.clear
                ],
                center: UnitPoint(x: 0.16, y: 0.18),
                startRadius: 20,
                endRadius: 560
            )

            Circle()
                .stroke(TrailStyle.ink.opacity(isDark ? 0.045 : 0.04), lineWidth: 1)
                .frame(width: 520, height: 520)
                .offset(x: -260, y: -150)

            Circle()
                .stroke(TrailStyle.ink.opacity(isDark ? 0.035 : 0.03), lineWidth: 1)
                .frame(width: 780, height: 780)
                .offset(x: -260, y: -150)

            Circle()
                .stroke(TrailStyle.accent.opacity(isDark ? 0.055 : 0.045), lineWidth: 1)
                .frame(width: 1040, height: 1040)
                .offset(x: -260, y: -150)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Brand column

    private var brandColumn: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    TrailBadge(size: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TagTrail")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(TrailStyle.ink)
                        Text("Your devices, in perspective")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(TrailStyle.accent)
                    }
                }

                Text("Find your things. Keep your history yours.")
                    .font(.largeTitle.weight(.semibold))
                    .tracking(-0.5)
                    .foregroundStyle(TrailStyle.ink)
                    .fixedSize(horizontal: false, vertical: true)

                Text("See your devices on a map and keep a private history of their reported locations.")
                    .font(.title3)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 0) {
                PrivacyNoteRow(
                    symbol: "lock.doc",
                    title: "Your credentials stay on this Mac",
                    detail: "Saved locally in an encrypted, owner-only file."
                )
                TrailHairline()
                PrivacyNoteRow(
                    symbol: "internaldrive",
                    title: "Your history stays local",
                    detail: "Reported locations are stored on this Mac."
                )
                TrailHairline()
                PrivacyNoteRow(
                    symbol: "map",
                    title: "You're in control",
                    detail: "Street address lookup is optional and off by default."
                )
            }

            Button {
                showingPrivacyInfo = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "info.circle")
                        .accessibilityHidden(true)
                    Text("Privacy and scope…")
                }
            }
            .buttonStyle(.trailGhost)
            .accessibilityLabel("Privacy and scope")
        }
    }

    // MARK: Action column

    private var actionColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                if model.connectionState == .loading {
                    loadingState
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: 0.985))
                        )
                } else {
                    signInCard
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: 0.985))
                        )
                }
            }
            .animation(
                TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion),
                value: model.connectionState == .loading
            )

            if let status = model.statusMessage {
                statusBanner(status)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .offset(y: -4))
                    )
            }
        }
        .animation(
            TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion),
            value: model.statusMessage
        )
    }

    private var signInCard: some View {
        CalmCard(paddingAmount: 24, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Get started")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(TrailStyle.ink)
                    Text("Connect an account, or try the app with sample data first.")
                        .font(.callout)
                        .foregroundStyle(TrailStyle.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        showingGoogleSignIn = true
                    } label: {
                        HStack(spacing: 8) {
                            Text("Sign in with Google…")
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.right")
                                .font(.callout.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.trailProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)

                    Text("Password & 2FA · trackers & Android phones")
                        .font(.caption)
                        .foregroundStyle(TrailStyle.inkMuted)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        importingCredentials = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.badge.plus")
                                .font(.callout.weight(.medium))
                                .accessibilityHidden(true)
                            Text("Import secrets.json…")
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.trailSecondary)

                    Text("For passkey & hardware-key accounts")
                        .font(.caption)
                        .foregroundStyle(TrailStyle.inkMuted)
                }

                OnboardingOptionRow(
                    symbol: "iphone",
                    title: "Apple Find My (iPhone & AirTag)…",
                    subtitle: "iPhones via iCloud 2FA & imported AirTag keyfiles"
                ) {
                    showingAppleSignIn = true
                }

                TrailHairline()

                Button {
                    guard !isEnteringDemo else { return }
                    isEnteringDemo = true
                    Task {
                        await model.enterDemo()
                        isEnteringDemo = false
                    }
                } label: {
                    HStack(spacing: 8) {
                        ZStack {
                            if isEnteringDemo {
                                ProgressView()
                                    .controlSize(.small)
                                    .transition(.opacity)
                            } else {
                                Image(systemName: "map")
                                    .font(.callout.weight(.medium))
                                    .accessibilityHidden(true)
                                    .transition(.opacity)
                            }
                        }
                        .frame(width: 16, height: 16)
                        .animation(
                            TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion),
                            value: isEnteringDemo
                        )

                        Text(isEnteringDemo ? "Opening Demo…" : "Explore Demo")
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.trailGhost)
                .disabled(model.isBusy || model.connectionState == .loading || isEnteringDemo)

                Text("Locations are reports, not continuous live tracking.")
                    .font(.caption)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle(isOn: Binding(
                    get: { model.initialGeocodingOptIn },
                    set: { model.setInitialGeocodingPreference($0) }
                )) {
                    Text("Resolve street addresses via Apple Maps")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(TrailStyle.inkSecondary)
                }
                .toggleStyle(.checkbox)

                TrailDisclosure(title: "Advanced setup", isExpanded: $showingMoreOptions) {
                    OnboardingOptionRow(
                        symbol: "globe",
                        title: "Choose browser / ChromeDriver…"
                    ) {
                        showingBrowserSetup = true
                    }
                }
            }
        }
    }

    private var loadingState: some View {
        CalmCard(paddingAmount: 24, cornerRadius: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 34, height: 34)
                        .background(TrailStyle.accentSoft, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.pollStageMessage ?? "Restoring your session…")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(TrailStyle.ink)
                        Text("Connecting to Google Find Hub")
                            .font(.caption)
                            .foregroundStyle(TrailStyle.accent)
                    }
                }

                Text("Complete sign-in or wait while TagTrail reconnects to Google Find Hub.")
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("Cancel", action: model.cancelProviderOperation)
                    .buttonStyle(.trailSecondary)
            }
        }
    }

    private func statusBanner(_ status: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: model.statusIsError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .font(.callout)
                .foregroundStyle(model.statusIsError ? TrailStyle.statusError : TrailStyle.accent)
                .padding(.top, 2)
                .accessibilityHidden(true)
            Text(status)
                .font(.callout)
                .foregroundStyle(model.statusIsError ? TrailStyle.statusError : TrailStyle.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: model.dismissStatus) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.trailIcon)
            .accessibilityLabel("Dismiss status message")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 8)
        .background(
            model.statusIsError ? TrailStyle.statusError.opacity(0.08) : TrailStyle.surface,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    model.statusIsError ? TrailStyle.statusError.opacity(0.28) : TrailStyle.hairline,
                    lineWidth: 1
                )
        }
    }
}

private struct PrivacyNoteRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.callout.weight(.medium))
                .foregroundStyle(TrailStyle.accent)
                .frame(width: 22, alignment: .center)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(TrailStyle.ink)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 12)
    }
}

private struct OnboardingOptionRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let symbol: String
    let title: String
    var subtitle: String? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: subtitle == nil ? .center : .top, spacing: 10) {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isHovered ? TrailStyle.accent : TrailStyle.inkMuted)
                    .frame(width: 18, alignment: .center)
                    .padding(.top, subtitle == nil ? 0 : 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(isHovered ? TrailStyle.ink : TrailStyle.inkSecondary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(TrailStyle.inkMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isHovered ? TrailStyle.ink.opacity(0.05) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(OptionRowButtonStyle())
        .onHover { over in
            withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                isHovered = over
            }
        }
    }
}

private struct OptionRowButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.985)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(
                TrailMotion.resolved(TrailMotion.press, reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}
