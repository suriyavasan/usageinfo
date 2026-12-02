import SwiftUI
import WebKit
import Network
import CryptoKit
import UsageInfoCore

enum WebAuthProviderKind: Identifiable {
    case claude
    case openai

    var id: String {
        switch self {
        case .claude: return "claude"
        case .openai: return "openai"
        }
    }

    var title: String {
        switch self {
        case .claude: return "Sign in to Claude (claude.ai)"
        case .openai: return "Sign in to ChatGPT (chatgpt.com)"
        }
    }

    var startURL: URL {
        switch self {
        case .claude: return URL(string: "https://claude.ai/login")!
        case .openai: return URL(string: "https://chatgpt.com/auth/login")!
        }
    }
}

/// Isolated in-app WKWebView sheet so UsageInfo maintains its own Claude/ChatGPT session without touching CLI refresh tokens.
struct WebAuthSheet: View {
    let kind: WebAuthProviderKind
    let coordinator: UsageCoordinator
    let onSuccess: () -> Void
    let onCancel: () -> Void

    @State private var statusText = "Sign in below — UsageInfo detects your session automatically."
    @State private var isVerifying = false
    @State private var checkTrigger = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(kind.title)
                    .font(.headline)
                Spacer()
                if isVerifying {
                    ProgressView().controlSize(.small)
                }
                Button("Verify Now") {
                    checkTrigger += 1
                }
                .buttonStyle(.bordered)
                Button("Cancel", action: onCancel)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6)
            }
            .padding(14)

            Divider()

            WebAuthRepresentable(
                kind: kind,
                checkTrigger: checkTrigger,
                onStatus: { statusText = $0 },
                onSessionCaptured: { result in
                    Task { await handleCaptured(result) }
                }
            )
            .frame(minWidth: 520, minHeight: 540)

            Divider()

            HStack {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    @MainActor
    private func handleCaptured(_ result: WebAuthCaptureResult) async {
        guard !isVerifying else { return }
        isVerifying = true
        defer { isVerifying = false }

        switch result {
        case .claude(let cookieHeader, let orgID):
            try? coordinator.secrets.saveSecret(cookieHeader, for: "claude_session_cookie")
            coordinator.updateSettings {
                $0.claudeSessionOrgID = orgID
                $0.enabledProviders.insert(.claude)
            }
            let snap = await coordinator.testAndConnect(provider: .claude)
            if !snap.windows.isEmpty {
                onSuccess()
            } else {
                statusText = snap.statusMessage ?? "Signed in, verifying usage endpoint..."
            }

        case .openai(let accessToken, let accountID, let cookieHeader):
            if let accessToken {
                try? coordinator.secrets.saveSecret(accessToken, for: "openai_access_token")
            }
            if let accountID {
                try? coordinator.secrets.saveSecret(accountID, for: "openai_account_id")
            }
            if let cookieHeader {
                try? coordinator.secrets.saveSecret(cookieHeader, for: "openai_session_cookie")
            }
            let snap = await coordinator.testAndConnect(provider: .openai)
            if !snap.windows.isEmpty {
                onSuccess()
            } else {
                statusText = snap.statusMessage ?? "Session detected, verifying limits..."
            }
        }
    }
}

enum WebAuthCaptureResult: Sendable {
    case claude(cookieHeader: String, orgID: String?)
    case openai(accessToken: String?, accountID: String?, cookieHeader: String?)
}

private struct WebAuthRepresentable: NSViewRepresentable {
    let kind: WebAuthProviderKind
    let checkTrigger: Int
    let onStatus: (String) -> Void
    let onSessionCaptured: (WebAuthCaptureResult) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(kind: kind, onStatus: onStatus, onSessionCaptured: onSessionCaptured)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        webView.load(URLRequest(url: kind.startURL))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        if context.coordinator.lastTrigger != checkTrigger {
            context.coordinator.lastTrigger = checkTrigger
            context.coordinator.probeSession()
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let kind: WebAuthProviderKind
        let onStatus: (String) -> Void
        let onSessionCaptured: (WebAuthCaptureResult) -> Void
        weak var webView: WKWebView?
        var lastTrigger = 0
        private var captured = false

        init(kind: WebAuthProviderKind, onStatus: @escaping (String) -> Void, onSessionCaptured: @escaping (WebAuthCaptureResult) -> Void) {
            self.kind = kind
            self.onStatus = onStatus
            self.onSessionCaptured = onSessionCaptured
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            probeSession()
        }

        func probeSession() {
            guard !captured, let webView else { return }
            let cookieStore = webView.configuration.websiteDataStore.httpCookieStore

            cookieStore.getAllCookies { [weak self] cookies in
                guard let self else { return }
                Task { @MainActor in
                    switch self.kind {
                    case .claude:
                        let matching = cookies.filter { $0.domain.contains("claude.ai") }
                        guard matching.contains(where: { $0.name == "sessionKey" }) else { return }
                        let header = matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                        self.onStatus("Claude session detected! Verifying organization...")
                        // Probe org ID via WKWebView JS or URLSession
                        if let orgID = await self.fetchClaudeOrg(cookieHeader: header) {
                            self.captured = true
                            self.onSessionCaptured(.claude(cookieHeader: header, orgID: orgID))
                        }

                    case .openai:
                        let matching = cookies.filter { $0.domain.contains("chatgpt.com") || $0.domain.contains("openai.com") }
                        let cookieHeader = matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                        let js = """
                        (async () => {
                          try {
                            const r = await fetch('https://chatgpt.com/api/auth/session', { credentials: 'include' });
                            if (!r.ok) return null;
                            const j = await r.json();
                            return JSON.stringify({ accessToken: j.accessToken || null, accountId: (j.account && j.account.id) || null });
                          } catch (e) { return null; }
                        })();
                        """
                        if let result = try? await webView.evaluateJavaScript(js),
                           let jsonStr = result as? String,
                           let data = jsonStr.data(using: .utf8),
                           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let tok = obj["accessToken"] as? String, !tok.isEmpty {
                            let acct = obj["accountId"] as? String
                            guard !self.captured else { return }
                            self.captured = true
                            self.onStatus("ChatGPT session verified!")
                            self.onSessionCaptured(.openai(accessToken: tok, accountID: acct, cookieHeader: cookieHeader))
                        }
                    }
                }
            }
        }

        private func fetchClaudeOrg(cookieHeader: String) async -> String? {
            guard let url = URL(string: "https://claude.ai/api/organizations") else { return nil }
            var req = URLRequest(url: url, timeoutInterval: 8)
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let orgs = try? JSONDecoder().decode([ClaudeOrganizationSummary].self, from: data),
                  let first = orgs.first(where: { $0.capabilities?.contains("chat") ?? true }) ?? orgs.first else {
                return nil
            }
            return first.uuid
        }
    }
}

/// Official desktop loopback PKCE OAuth helper for Google Antigravity Cloud fallback (opens default system browser).
enum GoogleAntigravityOAuthHelper {
    private static let clientID = "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com"

    @MainActor
    static func startSignIn() async throws -> String {
        let verifier = randomURLSafeString(length: 48)
        let challengeData = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Data(challengeData).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        let listener = try NWListener(using: .tcp, on: .any)
        let gate = OnceGate()
        let code: String = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                if case .ready = state, let port = listener.port {
                    let redirectURI = "http://127.0.0.1:\(port.rawValue)/callback"
                    var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
                    comps.queryItems = [
                        URLQueryItem(name: "client_id", value: clientID),
                        URLQueryItem(name: "redirect_uri", value: redirectURI),
                        URLQueryItem(name: "response_type", value: "code"),
                        URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/cloud-platform openid email"),
                        URLQueryItem(name: "code_challenge", value: challenge),
                        URLQueryItem(name: "code_challenge_method", value: "S256"),
                        URLQueryItem(name: "access_type", value: "offline"),
                        URLQueryItem(name: "prompt", value: "consent")
                    ]
                    if let url = comps.url {
                        Task { @MainActor in NSWorkspace.shared.open(url) }
                    }
                } else if case .failed(let err) = state, gate.claim() {
                    listener.cancel()
                    continuation.resume(throwing: err)
                }
            }

            listener.newConnectionHandler = { conn in
                conn.start(queue: .global())
                conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                    let reqStr = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    let firstLine = reqStr.split(separator: "\r\n").first.map(String.init) ?? ""
                    let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    let items = URLComponents(string: "http://localhost\(path)")?.queryItems
                    let authCode = items?.first(where: { $0.name == "code" })?.value

                    let html = "<html><body style='font-family:-apple-system;padding:40px;text-align:center'><h2>UsageInfo Connected</h2><p>You can close this tab and return to UsageInfo.</p></body></html>"
                    let httpResp = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                    conn.send(content: Data(httpResp.utf8), completion: .contentProcessed { _ in
                        conn.cancel()
                    })

                    if gate.claim() {
                        let port = listener.port?.rawValue ?? 0
                        listener.cancel()
                        if let authCode {
                            continuation.resume(returning: "\(authCode)|\(port)")
                        } else {
                            continuation.resume(throwing: ProviderFetchError.unauthenticated("Google OAuth cancelled"))
                        }
                    }
                }
            }
            listener.start(queue: .global())
        }

        let parts = code.split(separator: "|", maxSplits: 1).map(String.init)
        let authCode = parts[0]
        let port = parts.count > 1 ? parts[1] : "0"
        let redirectURI = "http://127.0.0.1:\(port)/callback"

        var tokenReq = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 10)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = "client_id=\(clientID)&code=\(authCode)&code_verifier=\(verifier)&redirect_uri=\(redirectURI)&grant_type=authorization_code"
        tokenReq.httpBody = Data(body.utf8)

        let (data, _) = try await URLSession.shared.data(for: tokenReq)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = (json["refresh_token"] as? String) ?? (json["access_token"] as? String) else {
            throw ProviderFetchError.unauthenticated("Failed to exchange Google OAuth code.")
        }
        return token
    }

    private static func randomURLSafeString(length: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
