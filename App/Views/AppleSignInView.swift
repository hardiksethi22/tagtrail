import SwiftUI
import UniformTypeIdentifiers

struct AppleSignInView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    @FocusState private var focusedField: Field?

    @State private var email = ""
    @State private var password = ""
    @State private var verificationCode = ""
    @State private var importingAccessory = false
    @State private var isImportingAccessory = false
    @State private var accessoryError: String?
    @State private var removingAccessoryID: String?
    @State private var isRefreshingDevices = false
    @State private var isDisconnecting = false
    @State private var confirmingDisconnect = false

    private enum Field: Hashable {
        case email
        case password
        case code
    }

    private var trimmedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedCode: String {
        verificationCode.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isAuthenticating: Bool {
        model.appleAuthStep == .authenticating
    }

    private var isRequires2FA: Bool {
        if case .requires2FA = model.appleAuthStep { return true }
        return false
    }

    private var canSubmitCredentials: Bool {
        !trimmedEmail.isEmpty && !password.isEmpty && !isAuthenticating
    }

    private var canSubmit2FA: Bool {
        trimmedCode.count == 6 && trimmedCode.allSatisfy(\.isNumber) && !isAuthenticating
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            TrailHairline()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    iCloudSection
                    accessorySection
                }
                .padding(20)
            }
            .scrollIndicators(.automatic)

            TrailHairline()
            footer
        }
        .frame(width: 540, height: 580)
        .background(TrailStyle.canvas)
        .onAppear {
            if email.isEmpty && !model.appleAccountEmail.isEmpty {
                email = model.appleAccountEmail
            }
            if !model.appleConnected {
                focusedField = isRequires2FA ? .code : .email
            }
        }
        .onDisappear {
            password = ""
            verificationCode = ""
        }
        .onChange(of: model.appleAuthStep) { _, newStep in
            switch newStep {
            case .requires2FA:
                password = ""
                focusedField = .code
            case .authenticated:
                password = ""
                verificationCode = ""
            case .idle:
                if !model.appleConnected && email.isEmpty {
                    focusedField = .email
                }
            case .authenticating:
                break
            }
        }
        .onChange(of: model.appleConnected) { _, connected in
            if connected {
                password = ""
                verificationCode = ""
                if email.isEmpty && !model.appleAccountEmail.isEmpty {
                    email = model.appleAccountEmail
                }
            }
        }
        .fileImporter(
            isPresented: $importingAccessory,
            allowedContentTypes: [.propertyList, .json],
            allowsMultipleSelection: false
        ) { result in
            handleAccessoryImport(result)
        }
        .fileDialogMessage("Choose an exported AirTag or Find My accessory keyfile (.plist or .json).")
        .fileDialogConfirmationLabel("Import Keyfile")
        .confirmationDialog(
            "Disconnect iCloud Account?",
            isPresented: $confirmingDisconnect,
            titleVisibility: .visible
        ) {
            Button("Disconnect iCloud", role: .destructive) {
                disconnect()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved iCloud session tokens will be removed from this Mac. Imported AirTag keyfiles and local location history stay intact.")
        }
    }

    // MARK: - Header & Footer

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            TrailBadge(size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("Apple Find My")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(TrailStyle.ink)
                Text("iCloud devices & imported AirTag keyfiles.")
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkSecondary)
            }
            Spacer(minLength: 8)
            Button("Close") {
                dismiss()
            }
            .buttonStyle(.trailSecondary)
            .controlSize(.small)
            .keyboardShortcut(.cancelAction)
            .fixedSize()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .background(TrailStyle.surface)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .font(.subheadline)
                .foregroundStyle(TrailStyle.inkMuted)
                .accessibilityHidden(true)
            Text("Encrypted local storage (0600) — no Keychain prompts.")
                .font(.subheadline)
                .foregroundStyle(TrailStyle.inkSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(TrailStyle.surface)
    }

    // MARK: - Section 1: iCloud Find My

    private var iCloudSection: some View {
        CalmCard(title: "iPhone, iPad, Mac & Watch", systemImage: "iphone") {
            VStack(alignment: .leading, spacing: 14) {
                if model.appleConnected {
                    connectedAccountContent
                        .transition(.opacity)
                } else if case .requires2FA(let method, let message) = model.appleAuthStep {
                    twoFactorContent(method: method, message: message)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .offset(y: -4))
                        )
                } else {
                    signInFormContent
                        .transition(.opacity)
                }

                if !model.appleConnected {
                    TrailHairline()
                    Text("Password is used once to sign in — only session tokens are saved in your encrypted local file (0600).")
                        .font(.subheadline)
                        .foregroundStyle(TrailStyle.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .animation(
                TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion),
                value: model.appleConnected
            )
            .animation(
                TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion),
                value: model.appleAuthStep
            )
        }
    }

    private var connectedAccountContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if differentiateWithoutColor {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(TrailStyle.statusSuccess)
                        .accessibilityHidden(true)
                } else {
                    Circle()
                        .fill(TrailStyle.statusSuccess)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Connected to iCloud")
                        .font(.body.weight(.medium))
                        .foregroundStyle(TrailStyle.ink)
                    Text(model.appleAccountEmail.isEmpty ? "iCloud Find My active" : model.appleAccountEmail)
                        .font(.callout)
                        .foregroundStyle(TrailStyle.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 0)
            }
            .padding(12)
            .background(TrailStyle.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if let error = model.appleAuthError {
                inlineErrorBanner(error)
            }

            HStack(spacing: 8) {
                Button {
                    refreshDevices()
                } label: {
                    HStack(spacing: 6) {
                        ZStack {
                            if isRefreshingDevices {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption.weight(.semibold))
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(width: 14, height: 14)
                        Text(isRefreshingDevices ? "Refreshing…" : "Refresh Devices")
                    }
                }
                .buttonStyle(.trailSecondary)
                .controlSize(.small)
                .disabled(isRefreshingDevices || isDisconnecting)
                .fixedSize()

                Spacer(minLength: 0)

                Button(role: .destructive) {
                    confirmingDisconnect = true
                } label: {
                    HStack(spacing: 6) {
                        if isDisconnecting {
                            ProgressView().controlSize(.mini)
                        }
                        Text(isDisconnecting ? "Disconnecting…" : "Disconnect iCloud")
                    }
                }
                .buttonStyle(.trailSecondary)
                .controlSize(.small)
                .disabled(isDisconnecting || isRefreshingDevices)
                .fixedSize()
            }
        }
    }

    private var signInFormContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sign in with your Apple Account to sync iCloud Find My devices on the map.")
                .font(.callout)
                .foregroundStyle(TrailStyle.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Apple Account Email")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(TrailStyle.inkSecondary)
                    TextField("you@icloud.com", text: $email)
                        .textFieldStyle(.roundedBorder)
                        .textContentType(.username)
                        .focused($focusedField, equals: .email)
                        .disabled(isAuthenticating)
                        .onSubmit {
                            focusedField = .password
                        }
                        .accessibilityLabel("Apple Account email")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Password")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(TrailStyle.inkSecondary)
                    SecureField("Apple Account password", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .textContentType(.password)
                        .focused($focusedField, equals: .password)
                        .disabled(isAuthenticating)
                        .onSubmit {
                            submitSignIn()
                        }
                        .accessibilityLabel("Apple Account password")
                }
            }

            if let error = model.appleAuthError {
                inlineErrorBanner(error)
            }

            HStack(spacing: 8) {
                Button {
                    submitSignIn()
                } label: {
                    HStack(spacing: 7) {
                        if isAuthenticating {
                            ProgressView()
                                .controlSize(.mini)
                                .frame(width: 14, height: 14)
                        }
                        Text(isAuthenticating ? "Signing In…" : "Sign In to iCloud")
                    }
                    .frame(minWidth: 132)
                }
                .buttonStyle(.trailProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmitCredentials)
                .fixedSize()

                Spacer(minLength: 0)
            }
        }
    }

    private func twoFactorContent(method: String, message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(TrailStyle.accent)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(formatted2FAMethod(method))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(TrailStyle.ink)
                    Text(message.isEmpty ? "Enter the 6-digit verification code sent by Apple." : message)
                        .font(.subheadline)
                        .foregroundStyle(TrailStyle.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(TrailStyle.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text("6-digit Verification Code")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(TrailStyle.inkSecondary)
                TextField("000000", text: $verificationCode)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3.monospacedDigit())
                    .focused($focusedField, equals: .code)
                    .disabled(isAuthenticating)
                    .frame(maxWidth: 180)
                    .onSubmit {
                        submit2FA()
                    }
                    .accessibilityLabel("6-digit verification code")
            }

            if let error = model.appleAuthError {
                inlineErrorBanner(error)
            }

            HStack(spacing: 8) {
                Button {
                    submit2FA()
                } label: {
                    HStack(spacing: 7) {
                        if isAuthenticating {
                            ProgressView()
                                .controlSize(.mini)
                                .frame(width: 14, height: 14)
                        }
                        Text(isAuthenticating ? "Verifying…" : "Verify Code")
                    }
                    .frame(minWidth: 108)
                }
                .buttonStyle(.trailProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit2FA)
                .fixedSize()

                Button("Start Over") {
                    password = ""
                    verificationCode = ""
                    model.resetAppleAuthFlow()
                }
                .buttonStyle(.trailGhost)
                .disabled(isAuthenticating)
                .fixedSize()

                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Section 2: AirTags & Find My Accessories

    private var accessorySection: some View {
        CalmCard(title: "AirTags & Find My Accessories", systemImage: "sensor.tag.radiowaves.forward.fill") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Button {
                        accessoryError = nil
                        importingAccessory = true
                    } label: {
                        HStack(spacing: 6) {
                            if isImportingAccessory {
                                ProgressView()
                                    .controlSize(.mini)
                                    .frame(width: 14, height: 14)
                            } else {
                                Image(systemName: "doc.badge.plus")
                                    .font(.callout.weight(.medium))
                                    .accessibilityHidden(true)
                            }
                            Text(isImportingAccessory ? "Importing…" : "Import AirTag Keyfile…")
                        }
                    }
                    .buttonStyle(.trailSecondary)
                    .controlSize(.small)
                    .disabled(isImportingAccessory)
                    .fixedSize()

                    Spacer(minLength: 0)

                    if !model.appleAccessoryNames.isEmpty {
                        Text("\(model.appleAccessoryNames.count)")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(TrailStyle.inkSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(TrailStyle.surfaceSubtle, in: Capsule(style: .continuous))
                            .accessibilityLabel("\(model.appleAccessoryNames.count) imported accessories")
                    }
                }

                if let accessoryError {
                    inlineErrorBanner(accessoryError)
                }

                if model.appleAccessoryNames.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "tag")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(TrailStyle.inkMuted)
                            .frame(width: 28, height: 28)
                            .background(TrailStyle.surfaceSubtle, in: Circle())
                            .accessibilityHidden(true)
                        Text("No AirTag keyfiles imported yet.")
                            .font(.callout)
                            .foregroundStyle(TrailStyle.inkMuted)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                } else {
                    VStack(spacing: 4) {
                        ForEach(model.appleAccessoryNames) { accessory in
                            accessoryRow(accessory)
                        }
                    }
                }

                TrailHairline()

                Text("Export your own AirTag .plist / .json keyfile first. TagTrail encrypts it locally (0600) and never bypasses Keychain or SIP.")
                    .font(.subheadline)
                    .foregroundStyle(TrailStyle.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func accessoryRow(_ accessory: AppleAccessorySummary) -> some View {
        let isRemoving = removingAccessoryID == accessory.id
        return HStack(spacing: 10) {
            Image(systemName: TrailDeviceIcon.symbol(for: accessory.name, network: "Apple Find My"))
                .font(.callout.weight(.medium))
                .foregroundStyle(TrailStyle.accent)
                .frame(width: 30, height: 30)
                .background(TrailStyle.accentSoft, in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(accessory.name)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(TrailStyle.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !accessory.model.isEmpty {
                    Text(accessory.model)
                        .font(.caption)
                        .foregroundStyle(TrailStyle.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 4)

            Button(role: .destructive) {
                removeAccessory(id: accessory.id)
            } label: {
                if isRemoving {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 14, height: 14)
                } else {
                    Image(systemName: "trash")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(TrailStyle.inkMuted)
                }
            }
            .buttonStyle(.trailIcon)
            .disabled(isRemoving)
            .help("Remove \(accessory.name)")
            .accessibilityLabel("Remove \(accessory.name)")
        }
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .padding(.vertical, 6)
        .background(TrailStyle.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Helpers

    private func inlineErrorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(TrailStyle.statusError)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(message)
                .font(.callout)
                .foregroundStyle(TrailStyle.statusError)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(TrailStyle.statusError.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func formatted2FAMethod(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Two-Factor Verification" }
        if trimmed == trimmed.lowercased() {
            return trimmed
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "-", with: " ")
                .localizedCapitalized
        }
        return trimmed
    }

    private func submitSignIn() {
        guard canSubmitCredentials else { return }
        let accountEmail = trimmedEmail
        let accountPassword = password
        Task {
            await model.startAppleSignIn(email: accountEmail, password: accountPassword)
        }
    }

    private func submit2FA() {
        guard canSubmit2FA else { return }
        let code = trimmedCode
        Task {
            await model.submitApple2FA(code: code)
        }
    }

    private func refreshDevices() {
        guard !isRefreshingDevices else { return }
        isRefreshingDevices = true
        Task {
            await model.refreshAppleDevices()
            isRefreshingDevices = false
        }
    }

    private func disconnect() {
        guard !isDisconnecting else { return }
        isDisconnecting = true
        Task {
            await model.disconnectApple()
            password = ""
            verificationCode = ""
            isDisconnecting = false
        }
    }

    private func removeAccessory(id: String) {
        guard removingAccessoryID == nil else { return }
        removingAccessoryID = id
        accessoryError = nil
        Task {
            await model.removeAppleAccessory(id: id)
            removingAccessoryID = nil
        }
    }

    private func handleAccessoryImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            isImportingAccessory = true
            accessoryError = nil
            Task {
                let scoped = url.startAccessingSecurityScopedResource()
                defer {
                    if scoped { url.stopAccessingSecurityScopedResource() }
                    isImportingAccessory = false
                }
                do {
                    try await model.importAppleAccessoryFile(at: url)
                } catch {
                    accessoryError = error.localizedDescription
                }
            }
        case .failure(let error):
            accessoryError = error.localizedDescription
        }
    }
}
