import AppKit
import SwiftUI
import WebKit

struct GoogleWebSignInView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var onFallbackBrowser: (() -> Void)? = nil
    var onImportSecrets: (() -> Void)? = nil
    let onComplete: (WebAuthentication) -> Void

    enum AuthStep: Int {
        case preparing = 0
        case signingIn = 1
        case unlockingKeys = 2
        case completing = 3

        var title: String {
            switch self {
            case .preparing: "Preparing secure sign-in…"
            case .signingIn: "Sign in with Google"
            case .unlockingKeys: "Unlock your Find Hub keys"
            case .completing: "Connecting your trackers…"
            }
        }

        var detail: String {
            switch self {
            case .preparing: "Opening a private temporary web view."
            case .signingIn: "TagTrail never sees your password."
            case .unlockingKeys: "Verify on your Android device to unlock shared vault keys."
            case .completing: "Finishing setup — your trackers will appear shortly."
            }
        }
    }

    private enum ContentPhase: Equatable {
        case preparing
        case web
        case error
        case completing
    }

    @State private var unlockURL: URL?
    @State private var step: AuthStep = .preparing
    @State private var errorMessage: String?
    @State private var isWebLoading = true
    @State private var showLoadingVeil = true
    @State private var hasOAuthToken = false
    @State private var webReloadToken = 0
    @State private var continueUnlockToken = 0
    @State private var loadTask: Task<Void, Never>?
    @State private var veilTimeoutTask: Task<Void, Never>?
    @State private var completeDismissTask: Task<Void, Never>?

    private var contentPhase: ContentPhase {
        if step == .completing { return .completing }
        if errorMessage != nil { return .error }
        if unlockURL != nil { return .web }
        return .preparing
    }

    private var showsHeaderSpinner: Bool {
        isWebLoading && (step == .signingIn || step == .unlockingKeys) && errorMessage == nil
    }

    private var showsHeaderReload: Bool {
        (step == .signingIn || step == .unlockingKeys) && errorMessage == nil
    }

    private var footerMessage: String {
        if step == .completing {
            return "Saving encrypted credentials locally…"
        }
        if errorMessage != nil {
            return "No session data was saved."
        }
        if step == .preparing {
            return "Opening private temporary web view…"
        }
        return "Private temporary web view — clears when closed."
    }

    private var footerIcon: String {
        if errorMessage != nil { return "exclamationmark.circle" }
        if step == .completing { return "checkmark.shield.fill" }
        return "lock.fill"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            TrailHairline()
            VStack(spacing: 0) {
                if step != .completing {
                    VStack(spacing: 0) {
                        browserRecommendationBanner
                        TrailHairline()
                    }
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .move(edge: .top))
                    )
                }
            }
            .clipped()
            .animation(TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion), value: step == .completing)

            contentArea
                .animation(TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion), value: contentPhase)

            TrailHairline()
            footerBar
        }
        .frame(width: 620, height: 720)
        .background(TrailStyle.canvas)
        .onAppear {
            startLoadingUnlockURL()
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
            veilTimeoutTask?.cancel()
            veilTimeoutTask = nil
            completeDismissTask?.cancel()
            completeDismissTask = nil
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            TrailBadge(size: 32)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Sign in with Google")
                        .font(.headline)
                        .foregroundStyle(TrailStyle.ink)
                    if step == .signingIn || step == .unlockingKeys {
                        Text(step == .signingIn ? "Step 1 of 2" : "Step 2 of 2")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(TrailStyle.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(TrailStyle.accentSoft, in: Capsule(style: .continuous))
                            .overlay {
                                Capsule(style: .continuous)
                                    .strokeBorder(TrailStyle.accentBorder, lineWidth: 1)
                            }
                            .transition(reduceMotion ? .identity : .opacity)
                    }
                }
                .animation(TrailMotion.resolved(TrailMotion.control, reduceMotion: reduceMotion), value: step)

                Text("Saved in an encrypted local file (no Keychain prompts).")
                    .font(.subheadline)
                    .foregroundStyle(TrailStyle.inkSecondary)
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 20, height: 20)
                    .opacity(showsHeaderSpinner ? 1 : 0)
                    .accessibilityHidden(!showsHeaderSpinner)

                Button {
                    webReloadToken += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.trailIcon)
                .frame(width: 28, height: 28)
                .opacity(showsHeaderReload ? 1 : 0)
                .disabled(!showsHeaderReload)
                .allowsHitTesting(showsHeaderReload)
                .help("Reload page")
                .accessibilityLabel("Reload page")
                .accessibilityHidden(!showsHeaderReload)
            }
            .frame(width: 52, alignment: .trailing)
            .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: showsHeaderSpinner)
            .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: showsHeaderReload)

            Button("Cancel", role: .cancel) {
                dismiss()
            }
            .buttonStyle(.trailSecondary)
            .controlSize(.small)
            .keyboardShortcut(.cancelAction)
            .fixedSize()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(TrailStyle.surface)
    }

    private var browserRecommendationBanner: some View {
        HStack(alignment: .center, spacing: 11) {
            ZStack {
                Circle()
                    .fill(TrailStyle.accentSoft)
                    .frame(width: 26, height: 26)
                Image(systemName: "key.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(TrailStyle.accent)
            }
            .accessibilityHidden(true)

            Text("In-app sign-in supports password & 2FA. For passkeys or hardware keys, import secrets.json.")
                .font(.callout)
                .foregroundStyle(TrailStyle.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let onImportSecrets {
                Button("Import secrets.json…") {
                    dismiss()
                    onImportSecrets()
                }
                .buttonStyle(.trailSecondary)
                .controlSize(.small)
                .fixedSize()
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(TrailStyle.surfaceSubtle)
    }

    private var contentArea: some View {
        ZStack {
            TrailStyle.canvas

            switch contentPhase {
            case .completing:
                centeredProgress(title: AuthStep.completing.title, detail: AuthStep.completing.detail)
                    .transition(.opacity)

            case .error:
                errorCard(errorMessage ?? "An unexpected error occurred.")
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))

            case .web:
                if let unlockURL {
                    webSessionContent(unlockURL: unlockURL)
                        .id(unlockURL)
                        .transition(.opacity)
                }

            case .preparing:
                centeredProgress(title: step.title, detail: step.detail)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func webSessionContent(unlockURL: URL) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if step == .signingIn && hasOAuthToken {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(TrailStyle.statusSuccess)
                            .accessibilityHidden(true)
                        Text("Signed in — continue when ready to unlock keys.")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(TrailStyle.ink)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Button("Continue to Key Unlock") {
                            continueUnlockToken += 1
                        }
                        .buttonStyle(.trailProminent)
                        .controlSize(.small)
                        .fixedSize()
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(TrailStyle.accentSoft)
                    TrailHairline()
                } else if step == .unlockingKeys {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                            .font(.callout)
                            .foregroundStyle(TrailStyle.accent)
                            .accessibilityHidden(true)
                        Text(AuthStep.unlockingKeys.detail)
                            .font(.callout)
                            .foregroundStyle(TrailStyle.inkSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(TrailStyle.surfaceSubtle)
                    TrailHairline()
                }
            }
            .clipped()
            .animation(TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion), value: step)
            .animation(TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion), value: hasOAuthToken)

            ZStack {
                TrailStyle.canvas

                GoogleAuthWebView(
                    unlockURL: unlockURL,
                    colorScheme: colorScheme,
                    reloadToken: webReloadToken,
                    continueUnlockToken: continueUnlockToken,
                    onStepChanged: { newStep in
                        if reduceMotion {
                            step = newStep
                        } else {
                            withAnimation(TrailMotion.control) {
                                step = newStep
                            }
                        }
                    },
                    onOAuthCaptured: { captured in
                        if reduceMotion {
                            hasOAuthToken = captured
                        } else {
                            withAnimation(TrailMotion.surface) {
                                hasOAuthToken = captured
                            }
                        }
                    },
                    onLoadingChanged: { loading in
                        isWebLoading = loading
                    },
                    onFirstPageFinished: {
                        dismissLoadingVeil()
                    },
                    onComplete: { auth in
                        if reduceMotion {
                            step = .completing
                        } else {
                            withAnimation(TrailMotion.surface) {
                                step = .completing
                            }
                        }
                        onComplete(auth)
                        completeDismissTask?.cancel()
                        completeDismissTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(350))
                            guard !Task.isCancelled else { return }
                            dismiss()
                        }
                    },
                    onFailure: { message in
                        dismissLoadingVeil()
                        errorMessage = message
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(showLoadingVeil ? 0 : 1)

                if showLoadingVeil {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("Loading Google sign-in…")
                            .font(.callout)
                            .foregroundStyle(TrailStyle.inkSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(TrailStyle.canvas)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }
            }
            .animation(TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion), value: showLoadingVeil)
        }
    }

    private func errorCard(_ message: String) -> some View {
        VStack {
            Spacer(minLength: 0)
            CalmCard(paddingAmount: 24) {
                VStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(TrailStyle.warningBadgeFill)
                            .frame(width: 48, height: 48)
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.title2)
                            .foregroundStyle(TrailStyle.warningBadgeInk)
                    }
                    .accessibilityHidden(true)

                    Text("Could not start Google sign-in")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(TrailStyle.ink)

                    Text(message)
                        .font(.callout)
                        .foregroundStyle(TrailStyle.inkSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    Button("Try Again") {
                        errorMessage = nil
                        step = .preparing
                        hasOAuthToken = false
                        showLoadingVeil = true
                        startLoadingUnlockURL()
                    }
                    .buttonStyle(.trailProminent)
                    .controlSize(.small)
                    .fixedSize()

                    if let onFallbackBrowser {
                        Button("Choose browser / ChromeDriver…") {
                            dismiss()
                            onFallbackBrowser()
                        }
                        .buttonStyle(.trailGhost)
                        .controlSize(.small)
                        .fixedSize()
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: 460)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func centeredProgress(title: String, detail: String) -> some View {
        VStack {
            Spacer(minLength: 0)
            CalmCard(paddingAmount: 24) {
                VStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(TrailStyle.accentSoft)
                            .frame(width: 44, height: 44)
                        ProgressView()
                            .controlSize(.regular)
                    }
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(TrailStyle.ink)
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(TrailStyle.inkSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: 380)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: footerIcon)
                .font(.subheadline)
                .foregroundStyle(TrailStyle.inkMuted)
                .accessibilityHidden(true)
            Text(footerMessage)
                .font(.subheadline)
                .foregroundStyle(TrailStyle.inkSecondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if errorMessage == nil && step != .completing, let onFallbackBrowser {
                Button("Choose browser / ChromeDriver…") {
                    dismiss()
                    onFallbackBrowser()
                }
                .buttonStyle(.trailGhost)
                .controlSize(.small)
                .fixedSize()
                .transition(.opacity)
            }
        }
        .frame(minHeight: 28)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(TrailStyle.surface)
        .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: contentPhase)
    }

    private func startLoadingUnlockURL() {
        loadTask?.cancel()
        veilTimeoutTask?.cancel()
        loadTask = Task { @MainActor in
            do {
                let url = try await model.fetchSecurityDomainUnlockURL()
                guard !Task.isCancelled else { return }
                showLoadingVeil = true
                unlockURL = url
                step = .signingIn
                startVeilSafetyTimeout()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func startVeilSafetyTimeout() {
        veilTimeoutTask?.cancel()
        veilTimeoutTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            dismissLoadingVeil()
        }
    }

    private func dismissLoadingVeil() {
        veilTimeoutTask?.cancel()
        veilTimeoutTask = nil
        guard showLoadingVeil else { return }
        if reduceMotion {
            showLoadingVeil = false
        } else {
            withAnimation(TrailMotion.surface) {
                showLoadingVeil = false
            }
        }
    }
}

private struct GoogleAuthWebView: NSViewRepresentable {
    let unlockURL: URL
    let colorScheme: ColorScheme
    let reloadToken: Int
    let continueUnlockToken: Int
    let onStepChanged: (GoogleWebSignInView.AuthStep) -> Void
    let onOAuthCaptured: (Bool) -> Void
    let onLoadingChanged: (Bool) -> Void
    let onFirstPageFinished: () -> Void
    let onComplete: (WebAuthentication) -> Void
    let onFailure: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            unlockURL: unlockURL,
            onStepChanged: onStepChanged,
            onOAuthCaptured: onOAuthCaptured,
            onLoadingChanged: onLoadingChanged,
            onFirstPageFinished: onFirstPageFinished,
            onComplete: onComplete,
            onFailure: onFailure
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: Coordinator.handlerName)
        let bridgeScript = WKUserScript(
            source: Coordinator.bridgeJavaScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        controller.addUserScript(bridgeScript)

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController = controller
        configuration.applicationNameForUserAgent = Self.safariUserAgentToken

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        Self.applyBackdropColor(to: webView, colorScheme: colorScheme)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        configuration.websiteDataStore.httpCookieStore.add(context.coordinator)

        context.coordinator.webView = webView
        if let startURL = URL(string: "https://accounts.google.com/EmbeddedSetup") {
            webView.load(URLRequest(url: startURL))
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastColorScheme != colorScheme {
            context.coordinator.lastColorScheme = colorScheme
            Self.applyBackdropColor(to: webView, colorScheme: colorScheme)
        }
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            webView.reload()
        }
        if context.coordinator.lastContinueUnlockToken != continueUnlockToken {
            context.coordinator.lastContinueUnlockToken = continueUnlockToken
            context.coordinator.advanceToUnlock()
        }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.teardown(webView: webView)
    }

    private static func applyBackdropColor(to webView: WKWebView, colorScheme: ColorScheme) {
        let appearanceName: NSAppearance.Name = colorScheme == .dark ? .darkAqua : .aqua
        var resolved = NSColor(TrailStyle.canvas)
        if let appearance = NSAppearance(named: appearanceName) {
            appearance.performAsCurrentDrawingAppearance {
                if let converted = resolved.usingColorSpace(.sRGB) {
                    resolved = converted
                }
            }
        }
        webView.underPageBackgroundColor = resolved
    }

    private static var safariUserAgentToken: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let version: String
        switch os.majorVersion {
        case 14: version = "17.6"
        case 15: version = "18.4"
        case 26...: version = "\(os.majorVersion).\(os.minorVersion)"
        default: version = "18.4"
        }
        return "Version/\(version) Safari/605.1.15"
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKHTTPCookieStoreObserver {
        static let handlerName = "tagtrailAuth"
        private static let allowedOAuthDomains: Set<String> = [
            "google.com",
            ".google.com",
            "accounts.google.com",
            ".accounts.google.com"
        ]

        static let bridgeJavaScript = """
        (function() {
            if (window !== window.top) { return; }
            if (location.protocol !== "https:") { return; }
            var host = (location.hostname || "").toLowerCase();
            if (host !== "accounts.google.com" && host !== "myaccount.google.com"
                && !host.endsWith(".accounts.google.com") && !host.endsWith(".myaccount.google.com")) {
                return;
            }
            function post(payload) {
                try {
                    window.webkit.messageHandlers.tagtrailAuth.postMessage(payload);
                } catch (e) {}
            }
            window.mm = {
                setVaultSharedKeys: function(str, vaultKeys) {
                    post({ type: "vaultKeys", vaultKeys: vaultKeys });
                },
                closeView: function() {
                    post({ type: "closeView" });
                }
            };
        })();
        """

        let unlockURL: URL
        let onStepChanged: (GoogleWebSignInView.AuthStep) -> Void
        let onOAuthCaptured: (Bool) -> Void
        let onLoadingChanged: (Bool) -> Void
        let onFirstPageFinished: () -> Void
        let onComplete: (WebAuthentication) -> Void
        let onFailure: (String) -> Void

        weak var webView: WKWebView?
        var lastReloadToken = 0
        var lastContinueUnlockToken = 0
        var lastColorScheme: ColorScheme?

        private var capturedOAuthToken: String?
        private var capturedEmail: String?
        private var didStartUnlockNavigation = false
        private var didReportFirstFinish = false
        private var didComplete = false
        private var cookieInspectionTask: Task<Void, Never>?
        private var closeViewTask: Task<Void, Never>?
        private var emailCaptureTask: Task<Void, Never>?

        init(
            unlockURL: URL,
            onStepChanged: @escaping (GoogleWebSignInView.AuthStep) -> Void,
            onOAuthCaptured: @escaping (Bool) -> Void,
            onLoadingChanged: @escaping (Bool) -> Void,
            onFirstPageFinished: @escaping () -> Void,
            onComplete: @escaping (WebAuthentication) -> Void,
            onFailure: @escaping (String) -> Void
        ) {
            self.unlockURL = unlockURL
            self.onStepChanged = onStepChanged
            self.onOAuthCaptured = onOAuthCaptured
            self.onLoadingChanged = onLoadingChanged
            self.onFirstPageFinished = onFirstPageFinished
            self.onComplete = onComplete
            self.onFailure = onFailure
        }

        func teardown(webView: WKWebView) {
            cookieInspectionTask?.cancel()
            cookieInspectionTask = nil
            closeViewTask?.cancel()
            closeViewTask = nil
            emailCaptureTask?.cancel()
            emailCaptureTask = nil
            webView.configuration.userContentController.removeAllUserScripts()
            webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
            webView.configuration.websiteDataStore.httpCookieStore.remove(self)
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            webView.stopLoading()
            capturedOAuthToken = nil
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            inspectCookies(in: cookieStore)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            onLoadingChanged(true)
        }

        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            inspectCookies(in: webView.configuration.websiteDataStore.httpCookieStore)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            if let httpResponse = navigationResponse.response as? HTTPURLResponse,
               let url = httpResponse.url {
                var headers: [String: String] = [:]
                for (key, value) in httpResponse.allHeaderFields {
                    if let k = key as? String, let v = value as? String {
                        headers[k] = v
                    }
                }
                let responseCookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
                processCookies(responseCookies)
            }
            inspectCookies(in: webView.configuration.websiteDataStore.httpCookieStore)
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onLoadingChanged(false)
            if !didReportFirstFinish {
                didReportFirstFinish = true
                onFirstPageFinished()
            }
            captureEmailIfAvailable(in: webView)
            inspectCookies(in: webView.configuration.websiteDataStore.httpCookieStore)
            maybeAdvanceToUnlock()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleNavigationError(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleNavigationError(error)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil,
               let url = navigationAction.request.url,
               Self.isAllowedPopupURL(url) {
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !didComplete else { return }
            guard message.frameInfo.isMainFrame else { return }
            let origin = message.frameInfo.securityOrigin
            guard origin.protocol.lowercased() == "https" else { return }
            let originHost = origin.host.lowercased()
            guard Self.isTrustedGoogleAuthHost(originHost) else { return }

            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }

            if type == "vaultKeys" {
                guard let vaultKeys = Self.serializeVaultKeys(body["vaultKeys"]), !vaultKeys.isEmpty else { return }
                guard let oauthToken = capturedOAuthToken, !oauthToken.isEmpty else {
                    onFailure("Google finished key unlock, but the OAuth session token was missing. Try signing in again.")
                    return
                }
                didComplete = true
                closeViewTask?.cancel()
                closeViewTask = nil
                let auth = WebAuthentication(
                    oauthToken: oauthToken,
                    vaultKeys: vaultKeys,
                    username: capturedEmail ?? ""
                )
                capturedOAuthToken = nil
                onComplete(auth)
            } else if type == "closeView" {
                closeViewTask?.cancel()
                closeViewTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled, let self, !self.didComplete else { return }
                    self.onFailure("Google closed key verification before finishing. Please try again or use ChromeDriver.")
                }
            }
        }

        private func inspectCookies(in cookieStore: WKHTTPCookieStore) {
            guard !didComplete else { return }
            cookieInspectionTask?.cancel()
            cookieInspectionTask = Task { @MainActor [weak self] in
                let cookies = await cookieStore.allCookies()
                guard !Task.isCancelled, let self, !self.didComplete else { return }
                self.processCookies(cookies)
            }
        }

        private func processCookies(_ cookies: [HTTPCookie]) {
            guard !didComplete else { return }
            guard let oauth = cookies.first(where: { cookie in
                let domain = cookie.domain.lowercased()
                return cookie.name == "oauth_token"
                    && !cookie.value.isEmpty
                    && cookie.isSecure
                    && Self.allowedOAuthDomains.contains(domain)
            }) else { return }

            let isFirstCapture = capturedOAuthToken == nil
            capturedOAuthToken = oauth.value
            if isFirstCapture {
                onOAuthCaptured(true)
            }
            maybeAdvanceToUnlock()
        }

        private func maybeAdvanceToUnlock() {
            guard capturedOAuthToken != nil, !didStartUnlockNavigation, !didComplete else { return }
            let host = (webView?.url?.host ?? "").lowercased()
            if host == "myaccount.google.com" || host.hasSuffix(".myaccount.google.com") {
                advanceToUnlock()
            }
        }

        func advanceToUnlock() {
            guard capturedOAuthToken != nil, !didStartUnlockNavigation, !didComplete, let webView else { return }
            didStartUnlockNavigation = true
            onStepChanged(.unlockingKeys)
            webView.load(URLRequest(url: unlockURL))
        }

        private func captureEmailIfAvailable(in webView: WKWebView) {
            guard capturedEmail == nil else { return }
            let script = """
            (function() {
                var selectors = [
                    '[data-email]',
                    '[data-identifier]',
                    'input[type="email"]',
                    'input[name="identifier"]',
                    'input[name="Email"]'
                ];
                for (var i = 0; i < selectors.length; i++) {
                    var el = document.querySelector(selectors[i]);
                    if (!el) continue;
                    var value = el.getAttribute('data-email') || el.getAttribute('data-identifier') || el.value || '';
                    value = value.trim();
                    if (value.indexOf('@') > 0 && value.indexOf(' ') === -1) return value;
                }
                var hinted = document.querySelector('[aria-label*="@"]');
                if (hinted) {
                    var label = hinted.getAttribute('aria-label') || '';
                    var match = label.match(/[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}/);
                    if (match) return match[0];
                }
                return null;
            })();
            """
            emailCaptureTask?.cancel()
            emailCaptureTask = Task { @MainActor [weak self] in
                guard !Task.isCancelled else { return }
                if let raw = try? await webView.evaluateJavaScript(script) as? String {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.contains("@"), !trimmed.contains(" "), trimmed.count <= 254 {
                        self?.capturedEmail = trimmed
                    }
                }
            }
        }

        private func handleNavigationError(_ error: Error) {
            guard !didComplete else { return }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
                return
            }
            onLoadingChanged(false)
            onFailure(error.localizedDescription)
        }

        private static func serializeVaultKeys(_ raw: Any?) -> String? {
            if let str = raw as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if let dict = raw as? [String: Any], !dict.isEmpty,
               JSONSerialization.isValidJSONObject(dict),
               let data = try? JSONSerialization.data(withJSONObject: dict),
               let text = String(data: data, encoding: .utf8) {
                return text
            }
            if let array = raw as? [Any], !array.isEmpty,
               JSONSerialization.isValidJSONObject(array),
               let data = try? JSONSerialization.data(withJSONObject: array),
               let text = String(data: data, encoding: .utf8) {
                return text
            }
            return nil
        }

        private static func isTrustedGoogleAuthHost(_ host: String) -> Bool {
            host == "accounts.google.com"
                || host == "myaccount.google.com"
                || host.hasSuffix(".accounts.google.com")
                || host.hasSuffix(".myaccount.google.com")
        }

        private static func isAllowedPopupURL(_ url: URL) -> Bool {
            guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else {
                return false
            }
            return isTrustedGoogleAuthHost(host)
        }
    }
}
