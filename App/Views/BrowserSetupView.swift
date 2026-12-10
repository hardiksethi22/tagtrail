import AppKit
import SwiftUI

struct BrowserSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var accountName = ""
    @State private var chromedriverPath = ""
    @State private var chromePath = ""
    @State private var errorMessage: String?
    @State private var detectedBrowserName: String?
    @State private var browserMajor: Int?
    @State private var driverMajor: Int?
    @State private var compatibility: BrowserLocator.DriverCompatibility = .unknown
    @State private var hasValidDriver = false
    @State private var hasValidBrowser = true

    let authenticate: (BrowserAuthentication) -> Void

    private var canContinue: Bool {
        let trimmed = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("@") && hasValidDriver && hasValidBrowser
    }

    private var probeKey: String {
        "\(chromePath)\n\(chromedriverPath)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    accountSection
                    browserSection
                    compatibilityBanner
                    requirements
                }
                .padding(22)
            }
            Divider()
            footer
        }
        .frame(width: 560, height: 560)
        .task(id: probeKey) {
            await refreshDetectedCapabilities()
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            TrailBadge(size: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text("Sign in with Google")
                    .font(.title3.weight(.semibold))
                Text("A visible browser opens so you can sign in directly and complete any 2FA prompts. TagTrail never sees your password.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(.quinary.opacity(0.45))
    }

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Google Account")
                .font(.subheadline.weight(.semibold))
            TextField("Google account email", text: $accountName, prompt: Text("you@gmail.com"))
                .textContentType(.emailAddress)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .accessibilityLabel("Google account email")
            if !accountName.isEmpty && !accountName.contains("@") {
                Label("Enter a complete email address.", systemImage: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var browserSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Chromium Browser & Driver")
                .font(.subheadline.weight(.semibold))

            LabeledContent("Browser") {
                HStack(spacing: 8) {
                    Text(chromePath.isEmpty ? "None detected" : URL(fileURLWithPath: chromePath).lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(chromePath.isEmpty ? .secondary : .primary)
                    Button("Choose…") {
                        if let resolved = chooseFile(resolveAppBundle: true) {
                            chromePath = resolved
                        }
                    }
                        .controlSize(.small)
                }
            }

            LabeledContent("ChromeDriver") {
                HStack(spacing: 8) {
                    Text(chromedriverPath.isEmpty ? "None detected" : URL(fileURLWithPath: chromedriverPath).lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(chromedriverPath.isEmpty ? .secondary : .primary)
                    Button("Choose…") {
                        if let resolved = chooseFile(resolveAppBundle: false) {
                            chromedriverPath = resolved
                        }
                    }
                        .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private var compatibilityBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let detectedBrowserName {
                Label(
                    "\(detectedBrowserName)\(browserMajor.map { " · Chromium \($0)" } ?? "")",
                    systemImage: "globe"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Label(
                    "No Chromium browser detected. Install Chrome, Brave, Chromium, Edge, or Vivaldi.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            switch compatibility {
            case .matched(let major):
                Label("ChromeDriver \(major) matches your selected browser.", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            case .mismatch(let browser, let driver):
                Label(
                    "Version mismatch: browser uses Chromium \(browser) while ChromeDriver is \(driver). Update ChromeDriver to major version \(browser) to avoid WebDriver errors.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            case .unknown:
                if chromedriverPath.isEmpty {
                    Text("Install a matching ChromeDriver (`brew install --cask chromedriver`) or pick the executable above.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let driverMajor {
                    Label("ChromeDriver \(driverMajor) ready.", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quinary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var requirements: some View {
        DisclosureGroup("How browser sign-in works") {
            VStack(alignment: .leading, spacing: 7) {
                Label("TagTrail never downloads browsers or alters system security settings.", systemImage: "info.circle")
                Label("A dedicated sign-in profile is kept in Application Support/TagTrail/browser-artifacts so your session survives retries; delete that folder to clear the helper session.", systemImage: "folder")
                Label("Sign-in and shared-vault key retrieval have a 5-minute deadline.", systemImage: "clock")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.top, 6)
        }
        .font(.caption.weight(.medium))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Continue in Browser", action: submit)
                .buttonStyle(.borderedProminent)
                .tint(TrailStyle.indigo)
                .keyboardShortcut(.defaultAction)
                .disabled(!canContinue)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func submit() {
        let user = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard user.contains("@") else {
            errorMessage = "Enter a full email address."
            return
        }
        guard let driver = BrowserLocator.resolveExecutable(from: URL(fileURLWithPath: chromedriverPath)) else {
            errorMessage = "Choose an executable ChromeDriver binary."
            return
        }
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
        errorMessage = nil
        authenticate(BrowserAuthentication(accountName: user, driverURL: driver, chromeURL: chrome))
        dismiss()
    }

    private func refreshDetectedCapabilities() async {
        let currentChrome = chromePath
        let currentDriver = chromedriverPath
        let result = await Task.detached(priority: .utility) { () -> (String, String, String?, Int?, Int?, BrowserLocator.DriverCompatibility, Bool, Bool) in
            let detectedDriver = currentDriver.isEmpty ? BrowserLocator.detectDriver() : nil
            let nextDriverPath = currentDriver.isEmpty ? (detectedDriver?.path ?? "") : currentDriver
            let driverURL = nextDriverPath.isEmpty ? nil : BrowserLocator.resolveExecutable(from: URL(fileURLWithPath: nextDriverPath))
            let driverValid = driverURL != nil

            let detectedChrome = currentChrome.isEmpty ? BrowserLocator.detectBrowser() : nil
            let nextChromePath = currentChrome.isEmpty ? (detectedChrome?.path ?? "") : currentChrome
            let resolvedBrowser: URL? = if nextChromePath.isEmpty {
                nil
            } else {
                BrowserLocator.resolveExecutable(from: URL(fileURLWithPath: nextChromePath))
            }
            let browserValid = nextChromePath.isEmpty ? true : resolvedBrowser != nil
            let name = BrowserLocator.browserName(for: resolvedBrowser)
            let bMajor = BrowserLocator.browserMajorVersion(for: resolvedBrowser)
            let dMajor = driverURL.flatMap { BrowserLocator.driverMajorVersion(for: $0) }
            let compat = BrowserLocator.driverCompatibility(browserMajor: bMajor, driverMajor: dMajor)
            return (nextChromePath, nextDriverPath, name, bMajor, dMajor, compat, driverValid, browserValid)
        }.value

        guard !Task.isCancelled, chromePath == currentChrome, chromedriverPath == currentDriver else { return }
        if chromePath.isEmpty && !result.0.isEmpty { chromePath = result.0 }
        if chromedriverPath.isEmpty && !result.1.isEmpty { chromedriverPath = result.1 }
        detectedBrowserName = result.2
        browserMajor = result.3
        driverMajor = result.4
        compatibility = result.5
        hasValidDriver = result.6
        hasValidBrowser = result.7
    }

    private func chooseFile(resolveAppBundle: Bool) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let resolved: URL?
        if resolveAppBundle {
            resolved = BrowserLocator.resolveExecutable(from: url)
        } else {
            resolved = BrowserLocator.isExecutableRegularFile(at: url) ? url : nil
        }
        guard let executable = resolved else {
            errorMessage = resolveAppBundle
                ? "Select a Chromium browser .app bundle or executable binary."
                : "Select a ChromeDriver executable binary, not a folder."
            return nil
        }
        errorMessage = nil
        return executable.path
    }
}
