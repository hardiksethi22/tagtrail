import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BrowserSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var emailFieldFocused: Bool

    @State private var useChromeDriverFallback = false
    @State private var showingChromeDriverFallback = false
    @State private var showingHowItWorks = false
    @State private var accountName = ""
    @State private var hasBlurredEmail = false
    @State private var attemptedSubmit = false
    @State private var chromedriverPath = ""
    @State private var chromePath = ""
    @State private var installedBrowsers: [BrowserLocator.InstalledBrowser] = []
    @State private var hasLoadedInstalledBrowsers = false
    @State private var errorMessage: String?
    @State private var detectedBrowserName: String?
    @State private var browserMajor: Int?
    @State private var driverMajor: Int?
    @State private var compatibility: BrowserLocator.DriverCompatibility = .unknown
    @State private var hasValidDriver = false
    @State private var hasValidBrowser = false
    @State private var isChecking = true
    @State private var isCheckingDriver = false
    @State private var allowMismatchOverride = false
    @State private var showAdvancedOverride = false
    @State private var copiedBrewCommand = false
    @State private var activeFilePicker: PickerTarget?
    @State private var copyResetTask: Task<Void, Never>?
    @State private var lastCompletedProbeKey: String?

    let authenticate: (BrowserAuthentication) -> Void

    private enum PickerTarget: String, Identifiable {
        case browser
        case driver
        var id: String { rawValue }
    }

    private static let brewInstallCommand = "brew install --cask chromedriver"

    private var hasVersionMismatch: Bool {
        if case .mismatch = compatibility { return true }
        return false
    }

    private var compatibilityAnimationKey: String {
        switch compatibility {
        case .matched(let major): "matched-\(major)"
        case .mismatch(let browser, let driver): "mismatch-\(browser)-\(driver)"
        case .unknown: "unknown-\(hasValidDriver)-\(chromedriverPath.isEmpty)-\(isCheckingDriver)"
        }
    }

    private var selectedMode: BrowserAuthentication.Mode {
        useChromeDriverFallback ? .chromedriver : .cdp
    }

    private var shouldShowEmailError: Bool {
        let trimmed = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasBlurredEmail || attemptedSubmit else { return false }
        switch selectedMode {
        case .cdp:
            return !trimmed.isEmpty && !trimmed.contains("@")
        case .chromedriver:
            return !trimmed.contains("@")
        }
    }

    private var canContinue: Bool {
        let trimmed = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasValidBrowser, !isChecking, !isCheckingDriver else { return false }
        switch selectedMode {
        case .cdp:
            return trimmed.isEmpty || trimmed.contains("@")
        case .chromedriver:
            guard trimmed.contains("@"), hasValidDriver else { return false }
            if hasVersionMismatch && !allowMismatchOverride { return false }
            return true
        }
    }

    private var probeKey: String {
        "\(useChromeDriverFallback)\n\(chromePath)\n\(chromedriverPath)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            TrailHairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    setupNoticeBanner

                    CalmCard(title: "Browser Session", systemImage: "globe") {
                        Text("Select a Chromium browser to launch an isolated sign-in profile.")
                            .font(.callout)
                            .foregroundStyle(TrailStyle.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        browserPickerRow
                        browserStatusLine
                    }

                    CalmCard(title: useChromeDriverFallback ? "Google Account" : "Google Account (Optional)", systemImage: "person.crop.circle") {
                        accountSection
                    }

                    TrailDisclosure(title: "ChromeDriver (Legacy)", isExpanded: $showingChromeDriverFallback) {
                        VStack(alignment: .leading, spacing: 12) {
                            Toggle("Use ChromeDriver instead of direct browser sign-in", isOn: $useChromeDriverFallback)
                                .toggleStyle(.checkbox)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(TrailStyle.inkSecondary)

                            VStack(alignment: .leading, spacing: 12) {
                                if useChromeDriverFallback {
                                    VStack(alignment: .leading, spacing: 12) {
                                        pathRow(
                                            title: "ChromeDriver",
                                            systemImage: "terminal",
                                            path: chromedriverPath,
                                            emptyText: isCheckingDriver ? "Checking…" : "No ChromeDriver detected",
                                            choose: { activeFilePicker = .driver }
                                        )
                                        chromeDriverCompatibilityBanner
                                    }
                                    .transition(
                                        reduceMotion
                                            ? .opacity
                                            : .opacity.combined(with: .offset(y: -4))
                                    )
                                } else {
                                    Text("Only needed if launching your Chromium browser directly doesn't work.")
                                        .font(.callout)
                                        .foregroundStyle(TrailStyle.inkMuted)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .transition(.opacity)
                                }
                            }
                            .clipped()
                            .animation(TrailMotion.resolved(TrailMotion.control, reduceMotion: reduceMotion), value: useChromeDriverFallback)
                        }
                        .padding(.top, 4)
                    }

                    requirements
                }
                .padding(20)
            }
            .scrollIndicators(.automatic)
            TrailHairline()
            footer
        }
        .background(TrailStyle.canvas)
        .frame(width: 620, height: 600)
        .task(id: probeKey) {
            await refreshDetectedCapabilities()
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
        .fileImporter(
            isPresented: Binding(
                get: { activeFilePicker != nil },
                set: { if !$0 { activeFilePicker = nil } }
            ),
            allowedContentTypes: activeFilePicker == .browser ? [.application, .item] : [.item],
            allowsMultipleSelection: false
        ) { result in
            guard let target = activeFilePicker else { return }
            activeFilePicker = nil
            handleFileSelection(result, target: target)
        }
        .fileDialogMessage(
            activeFilePicker == .browser
                ? "Select a Chromium browser .app bundle or executable binary."
                : "Select an executable ChromeDriver binary."
        )
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            TrailBadge(size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("Sign In with a Browser")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(TrailStyle.ink)
                Text("Launches an isolated Chromium window. TagTrail never sees your password.")
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(TrailStyle.surface)
    }

    private var setupNoticeBanner: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "info.circle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(TrailStyle.accent)
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("Use in-app “Sign in with Google” for the simplest setup")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(TrailStyle.ink)
                Text("This optional method launches a Chromium window or ChromeDriver, which Google may block (“This browser or app may not be secure”). For passkeys, importing secrets.json is most reliable.")
                    .font(.subheadline)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(TrailStyle.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(useChromeDriverFallback ? "Email address" : "Email (optional)") {
                TextField(
                    useChromeDriverFallback ? "you@gmail.com" : "Detected automatically in browser",
                    text: $accountName
                )
                .textContentType(.emailAddress)
                .textFieldStyle(.roundedBorder)
                .font(.body)
                .focused($emailFieldFocused)
                .onChange(of: emailFieldFocused) { wasFocused, isFocused in
                    if wasFocused && !isFocused && !accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        hasBlurredEmail = true
                    }
                }
                .accessibilityLabel(useChromeDriverFallback ? "Google account email address" : "Optional Google account email address")
                .frame(maxWidth: 320)
            }
            .font(.callout)

            Group {
                if shouldShowEmailError {
                    Label("Enter a complete email address.", systemImage: "exclamationmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(TrailStyle.statusError)
                        .transition(.opacity)
                }
            }
            .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: shouldShowEmailError)
        }
    }

    private var selectedBrowserDisplayLabel: String {
        if chromePath.isEmpty {
            return isChecking ? "Checking…" : "Choose a browser…"
        }
        let standardized = URL(fileURLWithPath: chromePath).standardizedFileURL
        if let match = installedBrowsers.first(where: { $0.url.standardizedFileURL == standardized }) {
            return match.isDefault ? "\(match.name) (Default)" : match.name
        }
        return detectedBrowserName ?? standardized.lastPathComponent
    }

    private var browserPickerSelection: Binding<String> {
        Binding(
            get: {
                guard !chromePath.isEmpty else { return "" }
                return URL(fileURLWithPath: chromePath).standardizedFileURL.path
            },
            set: { newPath in
                guard !newPath.isEmpty,
                      let resolved = BrowserLocator.resolveExecutable(from: URL(fileURLWithPath: newPath)) else {
                    return
                }
                let standardized = URL(fileURLWithPath: newPath).standardizedFileURL
                if let match = installedBrowsers.first(where: { $0.url.standardizedFileURL == standardized }) {
                    detectedBrowserName = match.name
                }
                hasValidBrowser = true
                chromePath = resolved.path
                BrowserLocator.setPreferredBrowserURL(resolved)
                errorMessage = nil
            }
        )
    }

    private var browserPickerRow: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Picker("Browser", selection: browserPickerSelection) {
                    if installedBrowsers.isEmpty && chromePath.isEmpty {
                        Text(isChecking ? "Checking…" : "No browser detected").tag("")
                    } else {
                        ForEach(installedBrowsers) { browser in
                            let label = browser.isDefault ? "\(browser.name) (Default)" : browser.name
                            Text(label).tag(browser.url.standardizedFileURL.path)
                        }
                        if !chromePath.isEmpty,
                           !installedBrowsers.contains(where: { $0.url.standardizedFileURL == URL(fileURLWithPath: chromePath).standardizedFileURL }) {
                            Text(selectedBrowserDisplayLabel)
                                .tag(URL(fileURLWithPath: chromePath).standardizedFileURL.path)
                        }
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.regular)
                .frame(maxWidth: 250, alignment: .leading)
                .disabled(installedBrowsers.isEmpty && chromePath.isEmpty)
                .help(chromePath.isEmpty ? "Select a Chromium browser" : chromePath)
                .accessibilityLabel("Browser")
                .accessibilityValue(selectedBrowserDisplayLabel)

                Button("Other…") {
                    activeFilePicker = .browser
                }
                .buttonStyle(.trailSecondary)
                .accessibilityLabel("Choose another Chromium browser app")
            }
        } label: {
            Text("Browser")
                .font(.callout)
        }
    }

    private var browserStatusLine: some View {
        Group {
            if isChecking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking installed Chromium browsers…")
                        .font(.callout)
                        .foregroundStyle(TrailStyle.inkSecondary)
                }
            } else if let detectedBrowserName {
                VStack(alignment: .leading, spacing: 4) {
                    Label(
                        "\(detectedBrowserName)\(browserMajor.map { " · Chromium \($0)" } ?? "")",
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.callout.weight(.medium).monospacedDigit())
                    .foregroundStyle(TrailStyle.statusSuccess)
                    Text("Your selection is saved for future sign-ins. First sign-in won't show existing browser accounts because Chromium blocks debugging your main profile.")
                        .font(.subheadline)
                        .foregroundStyle(TrailStyle.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Label(
                    "No Chromium browser detected — install Brave, Chrome, Chromium, Edge, or Vivaldi, or choose one above.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.callout.weight(.medium))
                .foregroundStyle(TrailStyle.statusWarning)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .topLeading)
        .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: isChecking)
        .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: detectedBrowserName)
    }

    private func pathRow(title: String, systemImage: String, path: String, emptyText: String, choose: @escaping () -> Void) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkMuted)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(path.isEmpty ? emptyText : URL(fileURLWithPath: path).lastPathComponent)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(path.isEmpty ? TrailStyle.inkMuted : TrailStyle.ink)
                    .help(path)
                Button("Choose…", action: choose)
                    .buttonStyle(.trailSecondary)
                    .accessibilityLabel("Choose \(title)")
            }
        } label: {
            Text(title)
                .font(.callout)
        }
    }

    private var chromeDriverCompatibilityBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isCheckingDriver {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking ChromeDriver compatibility…")
                        .font(.callout)
                        .foregroundStyle(TrailStyle.inkSecondary)
                }
            } else {
                switch compatibility {
                case .matched(let major):
                    Label("ChromeDriver \(major) matches your selected browser.", systemImage: "checkmark.circle.fill")
                        .font(.callout.weight(.medium).monospacedDigit())
                        .foregroundStyle(TrailStyle.statusSuccess)
                case .mismatch(let browser, let driver):
                    VStack(alignment: .leading, spacing: 8) {
                        Label(
                            "Version mismatch: browser uses Chromium \(browser) while ChromeDriver is \(driver). Update ChromeDriver to major version \(browser).",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.callout.weight(.medium).monospacedDigit())
                        .foregroundStyle(TrailStyle.statusWarning)
                        .fixedSize(horizontal: false, vertical: true)

                        TrailDisclosure(title: "Proceed anyway", isExpanded: $showAdvancedOverride) {
                            Toggle("Ignore major-version mismatch for this attempt", isOn: $allowMismatchOverride)
                                .toggleStyle(.checkbox)
                                .font(.callout)
                                .foregroundStyle(TrailStyle.inkSecondary)
                        }
                    }
                case .unknown:
                    if chromedriverPath.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Install ChromeDriver with Homebrew or select the binary above:")
                                .font(.callout)
                                .foregroundStyle(TrailStyle.inkSecondary)
                            brewCommandRow
                        }
                    } else if hasValidDriver {
                        Label(
                            driverMajor.map { "ChromeDriver \($0) selected. Browser version could not be compared automatically." }
                                ?? "ChromeDriver selected, but version could not be verified automatically. You can still continue.",
                            systemImage: "info.circle.fill"
                        )
                        .font(.callout)
                        .foregroundStyle(TrailStyle.accent)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .background(TrailStyle.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: compatibilityAnimationKey)
    }

    private var brewCommandRow: some View {
        HStack(spacing: 8) {
            Text(Self.brewInstallCommand)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(TrailStyle.ink)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            Button {
                TrailFormatters.copyToPasteboard(Self.brewInstallCommand)
                if reduceMotion {
                    copiedBrewCommand = true
                } else {
                    withAnimation(TrailMotion.control) {
                        copiedBrewCommand = true
                    }
                }
                copyResetTask?.cancel()
                copyResetTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    if reduceMotion {
                        copiedBrewCommand = false
                    } else {
                        withAnimation(TrailMotion.fade) {
                            copiedBrewCommand = false
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: copiedBrewCommand ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                    Text(copiedBrewCommand ? "Copied" : "Copy")
                }
                .font(.subheadline.weight(.medium))
                .frame(minWidth: 66)
            }
            .buttonStyle(.trailSecondary)
            .controlSize(.small)
            .accessibilityLabel("Copy Homebrew ChromeDriver install command")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(TrailStyle.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var requirements: some View {
        TrailDisclosure(title: "How browser sign-in works", isExpanded: $showingHowItWorks) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Direct browser sign-in connects to your Chromium browser with no ChromeDriver install required.", systemImage: "key.fill")
                Label("TagTrail never downloads browsers or alters system security settings.", systemImage: "info.circle")
                Label("A dedicated sign-in profile is kept in Application Support/TagTrail/browser-artifacts so your session survives retries.", systemImage: "folder")
                Label("Sign-in and shared-vault key retrieval have a five-minute deadline.", systemImage: "clock")
            }
            .font(.callout)
            .foregroundStyle(TrailStyle.inkSecondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Group {
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(TrailStyle.statusError)
                        .lineLimit(2)
                        .transition(.opacity)
                }
            }
            .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: errorMessage)

            Spacer(minLength: 8)
            Button("Cancel", role: .cancel) { dismiss() }
                .buttonStyle(.trailSecondary)
                .keyboardShortcut(.cancelAction)
            Button("Continue in Browser", action: submit)
                .buttonStyle(.trailProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canContinue)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(TrailStyle.surface)
    }

    private func submit() {
        attemptedSubmit = true
        let user = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        let chrome: URL?
        if chromePath.isEmpty {
            chrome = BrowserLocator.detectBrowser()
        } else {
            guard let resolved = BrowserLocator.resolveExecutable(from: URL(fileURLWithPath: chromePath)) else {
                errorMessage = "Choose a valid Chromium browser app or binary."
                return
            }
            chrome = resolved
        }

        switch selectedMode {
        case .cdp:
            if !user.isEmpty && !user.contains("@") {
                errorMessage = "Enter a full email address or leave email blank."
                return
            }
            guard let chrome else {
                errorMessage = "Choose a Chromium browser app or binary."
                return
            }
            BrowserLocator.setPreferredBrowserURL(chrome)
            errorMessage = nil
            authenticate(.cdp(chromeURL: chrome, accountName: user))
            dismiss()

        case .chromedriver:
            guard user.contains("@") else {
                errorMessage = "Enter a full email address."
                return
            }
            guard let driver = BrowserLocator.resolveExecutable(from: URL(fileURLWithPath: chromedriverPath)) else {
                errorMessage = "Choose an executable ChromeDriver binary."
                return
            }
            if let chrome {
                BrowserLocator.setPreferredBrowserURL(chrome)
            }
            errorMessage = nil
            authenticate(.chromeDriver(accountName: user, driverURL: driver, chromeURL: chrome))
            dismiss()
        }
    }

    private func refreshDetectedCapabilities() async {
        let initialKey = probeKey
        guard initialKey != lastCompletedProbeKey else { return }

        let shouldScanBrowsers = !hasLoadedInstalledBrowsers
        let currentChrome = chromePath
        let currentDriver = chromedriverPath
        let checkDriver = useChromeDriverFallback

        if shouldScanBrowsers {
            isChecking = true
        }
        if checkDriver {
            isCheckingDriver = true
        }

        let result = await Task.detached(priority: .utility) { () -> (String, String, String?, Int?, Int?, BrowserLocator.DriverCompatibility, Bool, Bool, [BrowserLocator.InstalledBrowser]?) in
            let browsers = shouldScanBrowsers ? BrowserLocator.detectInstalledBrowsers() : nil
            let detectedChrome = currentChrome.isEmpty ? BrowserLocator.detectBrowser() : nil
            let nextChromePath = currentChrome.isEmpty ? (detectedChrome?.path ?? "") : currentChrome
            let resolvedBrowser: URL? = if nextChromePath.isEmpty {
                nil
            } else {
                BrowserLocator.resolveExecutable(from: URL(fileURLWithPath: nextChromePath))
            }
            let browserValid = !nextChromePath.isEmpty && resolvedBrowser != nil
            let name = BrowserLocator.browserName(for: resolvedBrowser)
            let bMajor = BrowserLocator.browserMajorVersion(for: resolvedBrowser)

            guard checkDriver else {
                return (nextChromePath, currentDriver, name, bMajor, nil, .unknown, false, browserValid, browsers)
            }

            let detectedDriver = currentDriver.isEmpty ? BrowserLocator.detectDriver() : nil
            let nextDriverPath = currentDriver.isEmpty ? (detectedDriver?.path ?? "") : currentDriver
            let driverURL = nextDriverPath.isEmpty ? nil : BrowserLocator.resolveExecutable(from: URL(fileURLWithPath: nextDriverPath))
            let driverValid = driverURL != nil
            let dMajor = driverURL.flatMap { BrowserLocator.driverMajorVersion(for: $0) }
            let compat = BrowserLocator.driverCompatibility(browserMajor: bMajor, driverMajor: dMajor)
            return (nextChromePath, nextDriverPath, name, bMajor, dMajor, compat, driverValid, browserValid, browsers)
        }.value

        guard !Task.isCancelled, chromePath == currentChrome, chromedriverPath == currentDriver, useChromeDriverFallback == checkDriver else { return }
        let resolvedChrome = chromePath.isEmpty && !result.0.isEmpty ? result.0 : chromePath
        let resolvedDriver = checkDriver && chromedriverPath.isEmpty && !result.1.isEmpty ? result.1 : chromedriverPath
        lastCompletedProbeKey = "\(checkDriver)\n\(resolvedChrome)\n\(resolvedDriver)"
        if let scannedBrowsers = result.8 {
            installedBrowsers = scannedBrowsers
            hasLoadedInstalledBrowsers = true
        }
        if chromePath != resolvedChrome { chromePath = resolvedChrome }
        if chromedriverPath != resolvedDriver { chromedriverPath = resolvedDriver }
        detectedBrowserName = result.2
        browserMajor = result.3
        driverMajor = result.4
        compatibility = result.5
        hasValidDriver = result.6
        hasValidBrowser = result.7
        if case .mismatch = result.5 {
            // Preserve user's override only while mismatch remains active
        } else {
            allowMismatchOverride = false
            showAdvancedOverride = false
        }
        isChecking = false
        isCheckingDriver = false
    }

    private func handleFileSelection(_ result: Result<[URL], Error>, target: PickerTarget) {
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let resolved: URL?
            switch target {
            case .browser:
                resolved = BrowserLocator.resolveExecutable(from: url)
            case .driver:
                resolved = BrowserLocator.isExecutableRegularFile(at: url) ? url : nil
            }
            guard let executable = resolved else {
                errorMessage = target == .browser
                    ? "Select a Chromium browser .app bundle or executable binary."
                    : "Select a ChromeDriver executable binary, not a folder."
                return
            }
            errorMessage = nil
            switch target {
            case .browser:
                chromePath = executable.path
                BrowserLocator.setPreferredBrowserURL(executable)
            case .driver:
                chromedriverPath = executable.path
            }
        }
    }
}
