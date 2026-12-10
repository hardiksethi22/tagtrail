import AppKit
import SwiftUI

struct BrowserSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var accountName = ""
    @State private var chromedriverPath = ""
    @State private var chromePath = ""
    @State private var errorMessage: String?

    let authenticate: (BrowserAuthentication) -> Void

    private var selectedBrowserURL: URL? {
        chromePath.isEmpty ? BrowserLocator.detectBrowser() : URL(fileURLWithPath: chromePath)
    }

    private var selectedDriverURL: URL? {
        chromedriverPath.isEmpty ? nil : URL(fileURLWithPath: chromedriverPath)
    }

    private var browserName: String? {
        BrowserLocator.browserName(for: selectedBrowserURL)
    }

    private var browserMajor: Int? {
        BrowserLocator.browserMajorVersion(for: selectedBrowserURL)
    }

    private var driverMajor: Int? {
        guard let selectedDriverURL else { return nil }
        return BrowserLocator.driverMajorVersion(for: selectedDriverURL)
    }

    private var compatibility: BrowserLocator.DriverCompatibility {
        BrowserLocator.driverCompatibility(browserMajor: browserMajor, driverMajor: driverMajor)
    }

    private var canContinue: Bool {
        let trimmed = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("@")
            && FileManager.default.isExecutableFile(atPath: chromedriverPath)
            && selectedBrowserURL.map { FileManager.default.isExecutableFile(atPath: $0.path) } ?? true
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
        .onAppear(perform: prefillDetectedPaths)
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
                    Button("Choose…") { chromePath = chooseFile() ?? chromePath }
                        .controlSize(.small)
                }
            }

            LabeledContent("ChromeDriver") {
                HStack(spacing: 8) {
                    Text(chromedriverPath.isEmpty ? "None detected" : URL(fileURLWithPath: chromedriverPath).lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(chromedriverPath.isEmpty ? .secondary : .primary)
                    Button("Choose…") { chromedriverPath = chooseFile() ?? chromedriverPath }
                        .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private var compatibilityBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let browserName {
                Label(
                    "\(browserName)\(browserMajor.map { " · Chromium \($0)" } ?? "")",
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
        let driver = URL(fileURLWithPath: chromedriverPath)
        guard user.contains("@") else {
            errorMessage = "Enter a full email address."
            return
        }
        guard FileManager.default.isExecutableFile(atPath: driver.path) else {
            errorMessage = "Choose an executable ChromeDriver."
            return
        }
        let chrome = chromePath.isEmpty ? BrowserLocator.detectBrowser() : URL(fileURLWithPath: chromePath)
        if let chrome, !FileManager.default.isExecutableFile(atPath: chrome.path) {
            errorMessage = "The selected browser is not executable."
            return
        }
        errorMessage = nil
        authenticate(BrowserAuthentication(accountName: user, driverURL: driver, chromeURL: chrome))
        dismiss()
    }

    private func prefillDetectedPaths() {
        if chromedriverPath.isEmpty, let driver = BrowserLocator.detectDriver() {
            chromedriverPath = driver.path
        }
        if chromePath.isEmpty, let browser = BrowserLocator.detectBrowser() {
            chromePath = browser.path
        }
    }

    private func chooseFile() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK else { return nil }
        return panel.url?.path
    }
}
