import SwiftUI
#if PHRABIT_ACCOUNT_PILOT
import AuthenticationServices
#if PHRABIT_TABS_DEVICE_ONLY || PHRABIT_GUEST_OWNER_VOICE
#error("Account confirmation requires a separate pilot")
#endif
#endif
import UIKit
import WebKit
import PhrabitCaptureCore

#if PHRABIT_TABS_DEVICE_ONLY && PHRABIT_GUEST_OWNER_VOICE
#error("Device verification cannot use the voice trial")
#endif

@main
struct GuestTabsApp: App {
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @StateObject private var tabs = GuestTabsController()

    var body: some Scene {
        WindowGroup {
            Group {
                if let web = tabs.web {
                    GuestTabsView(web: web)
                        #if PHRABIT_ACCOUNT_PILOT
                        .sheet(item: $tabs.accountPrompt, onDismiss: tabs.finishAccountPrompt) { prompt in
                            AccountPromptView(prompt: prompt, choose: tabs.chooseAccountOption)
                        }
                        #endif
                        #if PHRABIT_GUEST_OWNER_VOICE
                        .sheet(isPresented: $tabs.showTicket) {
                            OwnerTrialSheet(tabs: tabs)
                        }
                        #endif
                        #if PHRABIT_TABS_DEVICE_ONLY
                        .alert("登録済みの端末キーを確認しますか？", isPresented: $tabs.askConsent) {
                            Button("キャンセル", role: .cancel) { tabs.cancel() }
                            Button("確認する") { tabs.verifyKey() }
                        } message: {
                            Text("検証先に端末の署名を送ります。キーの作り直し・録音・翻訳はしません。")
                        }
                        .overlay {
                            if tabs.verifying {
                                VStack {
                                    ProgressView("端末キーを確認中…")
                                    Button("中止") { tabs.cancel() }
                                }.padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                            }
                        }
                        .alert(tabs.checkResult, isPresented: $tabs.setupCompleted) {
                            Button("閉じる", role: .cancel) {}
                        }
                        #else
                        .alert("音声翻訳のデータ送信", isPresented: $tabs.askConsent) {
                            Button("今は使わない", role: .cancel) { tabs.cancel() }
                            Button("18歳以上です。同意して録音") { tabs.accept() }
                        } message: {
                            Text("不正利用防止のためAppleの仕組みで端末を確認し、マイクの許可後に録音します。\n\n「停止して翻訳」を押したときだけ、音声をOpenAIに、認識した日本語をGoogle Geminiに送ります。14.8秒で自動停止すると送信しません。\n\n詳細は右上のメニュー、同意の取り消しはログイン欄から。")
                        }
                        .alert("マイクがオフです", isPresented: $tabs.microphoneDenied) {
                            Button("閉じる", role: .cancel) {}
                            Button("設定を開く") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            }
                        } message: {
                            Text("設定でPhrabitのマイクをオンにし、戻ってから「音声」を押してください。録音や音声の送信はしていません。")
                        }
                        #endif
                        .overlay {
                            if tabs.failed {
                                ContentUnavailableView {
                                    Label("Phrabitを開けませんでした", systemImage: "wifi.exclamationmark")
                                } description: {
                                    Text("通信を確認してからお試しください。")
                                } actions: {
                                    Button("再読み込み") { tabs.load() }
                                }
                                .background(.background)
                            }
                        }
                } else {
                    Text("接続先が設定されていません。")
                }
            }
            .onChange(of: phase, initial: true) { _, next in tabs.changePhase(next) }
            .onReceive(NotificationCenter.default.publisher(for: CaptureLaunchRequest.notification)) { _ in
                if phase == .active { tabs.openFromControl() }
            }
        }
    }
}

#if PHRABIT_GUEST_OWNER_VOICE
private struct OwnerTrialSheet: View {
    @ObservedObject var tabs: GuestTabsController
    @State private var ticket = ""
    @State private var checking = false
    @State private var notice = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("本人用・音声翻訳は1回だけ") {
                    Text("画面確認コードとは別の音声試験コードです。確認だけでは録音しません。")
                    if !tabs.trialReady {
                        SecureField("音声試験コード", text: $ticket)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button(checking ? "確認中…" : "試験枠を確認（録音なし）") {
                            checking = true
                            let value = ticket.trimmingCharacters(in: .whitespacesAndNewlines)
                            ticket = ""
                            Task {
                                let ready = await tabs.prepareTrial(value)
                                notice = ready ? "準備できました。閉じてからロック画面のPhrabitを押してください。" : "試験枠を確認できません。録音・送信はしていません。"
                                checking = false
                            }
                        }.disabled(checking || ticket.isEmpty)
                    }
                    if !notice.isEmpty { Text(notice) }
                }
            }
            .navigationTitle("音声試験の準備")
            .toolbar { Button("閉じる") { tabs.showTicket = false }.disabled(checking) }
            .interactiveDismissDisabled(checking)
        }
    }
}
#endif

#if PHRABIT_ACCOUNT_PILOT
private struct AccountPrompt: Identifiable {
    let id = UUID()
    let page: UUID
    let nonce: String
    let purpose: String
    let reply: (Any?, String?) -> Void
}

private struct AccountPromptView: View {
    let prompt: AccountPrompt
    let choose: (UUID, [String: String]) -> Void
    @State private var authorizing = false

    var body: some View {
        let login = prompt.purpose == "login"
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(login ? "ログインは任意です" : "削除するアカウントの確認").font(.title2.bold())
                Text(login
                     ? "ログインすると保存と学習記録を同期できます。以前の記録を見るには、前と同じ方法でログインしてください。ゲストの記録は別に残ります。"
                     : "ログイン中と同じアカウントを選んでください。本人確認だけでは削除されません。")
                if login {
                    Text("Appleでメールを非公開にすると、以前のGoogleアカウントとは別の記録になることがあります。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                SignInWithAppleButton(.signIn) { request in
                    authorizing = true
                    request.requestedScopes = login ? [.email] : []
                    request.nonce = prompt.nonce
                    request.state = prompt.id.uuidString
                } onCompletion: { result in
                    authorizing = false
                    guard case .success(let authorization) = result else {
                        if case .failure(let error) = result,
                           (error as? ASAuthorizationError)?.code == .canceled { return }
                        choose(prompt.id, ["failure": "apple"])
                        return
                    }
                    guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                          credential.state == prompt.id.uuidString,
                          let data = credential.identityToken, (1...16384).contains(data.count),
                          let token = String(data: data, encoding: .utf8) else {
                        choose(prompt.id, ["failure": "credential"])
                        return
                    }
                    var response = ["provider": "apple", "token": token]
                    if !login, let code = credential.authorizationCode, (1...2048).contains(code.count),
                       let value = String(data: code, encoding: .utf8) {
                        response["authorizationCode"] = value
                    }
                    choose(prompt.id, response)
                }
                .signInWithAppleButtonStyle(.white)
                .frame(height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                if login || prompt.purpose == "linked" {
                    Button {
                        choose(prompt.id, ["provider": "google"])
                    } label: {
                        Text("Googleでログイン").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                            .foregroundStyle(.black).background(.white, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                Button(login ? "ログインせずに使う" : "キャンセル") {
                    choose(prompt.id, ["failure": "cancelled"])
                }.frame(maxWidth: .infinity, minHeight: 44)
                if login {
                    Button("音声送信の同意を取り消す") {
                        choose(prompt.id, ["provider": "revoke"])
                    }.frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .disabled(authorizing)
            .padding(24)
        }
        .presentationDetents([.fraction(0.72), .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(authorizing)
        .preferredColorScheme(.dark)
    }
}
#endif

private struct GuestTabsView: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor
private final class GuestTabsController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    @Published var askConsent = false
    @Published var failed = false
    private(set) var web: WKWebView?
    private let config = GuestTabsConfiguration()
    private let browser = CaptureBrowserLogin()
    #if PHRABIT_TABS_DEVICE_ONLY
    @Published var setupCompleted = false
    @Published var verifying = false
    @Published var checkResult = ""
    #else
    @Published var microphoneDenied = false
    private let recorder = AudioRecorder()
    #endif
    private var context: String?
    private var target: GuestBetaTranslation.Target?
    private var pendingUntil: TimeInterval = 0
    private var active = false
    private var recording = false
    private var operation: UUID?
    private var task: Task<Void, Never>?
    private var pageID = UUID()
    private var loggingIn = false

    private func waitForForeground(_ page: UUID) async {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !active && page == pageID && !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    #if PHRABIT_ACCOUNT_PILOT
    @Published var accountPrompt: AccountPrompt?
    private var accountReply: AccountPrompt?
    private var accountResult: [String: String]?

    func chooseAccountOption(_ id: UUID, _ result: [String: String]) {
        guard accountPrompt?.id == id else { return }
        accountResult = result
        accountPrompt = nil
    }

    func finishAccountPrompt() {
        guard let prompt = accountReply else { return }
        let value = accountResult ?? ["failure": "cancelled"]
        accountReply = nil
        accountResult = nil
        Task {
            if value["provider"] != nil { await waitForForeground(prompt.page) }
            loggingIn = false
            guard !Task.isCancelled, active, prompt.page == pageID, !failed, operation == nil, config?.permits(web?.url) == true else {
                prompt.reply(["failure": "page"], nil)
                return
            }
            prompt.reply(value, nil)
        }
    }
    #endif
    #if !PHRABIT_TABS_DEVICE_ONLY && !PHRABIT_GUEST_OWNER_VOICE
    private let betaStore = KeychainGuestAttestKeyStore(scope: .firstEnrollmentProbe)
    private let consentKey = "phrabit.tabs.beta.audio-consent-v1"
    private var consent: Bool {
        guard let config, let key = try? betaStore.read(),
              let marker = try? config.betaConsentMarker(for: key) else { return false }
        return UserDefaults.standard.data(forKey: consentKey) == marker
    }
    private var explanationUntil: TimeInterval = 0
    private var explanationID: UUID?
    private var explanationAvailable: Bool {
        guard active, !loggingIn, operation == nil, consent, config?.permits(web?.url) == true,
              let path = web?.url?.path else { return false }
        return ["", "/", "/add", "/library"].contains(path)
    }
    #else
    private let consentKey = "phrabit.tabs.audio-consent-v1"
    private var consent: Bool {
        guard let config else { return false }
        return UserDefaults.standard.string(forKey: consentKey) == config.api.absoluteString
    }
    #endif
    #if PHRABIT_GUEST_OWNER_VOICE
    @Published var showTicket = false
    private var trial: GuestOwnerVoiceClient?
    var trialReady: Bool { trial?.ready == true }

    func prepareTrial(_ ticket: String) async -> Bool {
        guard active, showTicket, let config, operation == nil else { return false }
        let page = pageID
        do {
            let candidate = try GuestOwnerVoiceClient(origin: config.api.absoluteString, ticket: ticket)
            try await candidate.checkWithoutAudio()
            guard active, showTicket, page == pageID, onTranslationTab, candidate.ready else { return false }
            trial = candidate
            return true
        } catch {
            return false
        }
    }
    #endif

    override init() {
        super.init()
        guard config != nil else { return }
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = .default()
        let content = settings.userContentController
        content.addScriptMessageHandler(self, contentWorld: .page, name: "phrabitApp")
        content.addScriptMessageHandler(self, contentWorld: .defaultClient, name: "phrabitTap")
        let taps = """
        document.addEventListener('click', event => {
          if (!event.isTrusted) return;
          if (event.target.closest('button[data-phrabit-explain]:enabled')) {
            window.webkit.messageHandlers.phrabitTap.postMessage('explanation');
            return;
          }
          const button = event.target.closest('button[data-phrabit-mic]:enabled');
          if (button) window.webkit.messageHandlers.phrabitTap.postMessage(button.dataset.phrabitMic);
        }, true);
        """
        content.addUserScript(WKUserScript(source: taps, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        let view = WKWebView(frame: .zero, configuration: settings)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.scrollView.contentInsetAdjustmentBehavior = .never
        web = view
        #if !PHRABIT_TABS_DEVICE_ONLY
        recorder.onTimeLimit = { [weak self] in self?.cancel("14.8秒で停止しました。音声は送信していません。") }
        recorder.onFailure = { [weak self] in self?.cancel("録音できませんでした。") }
        recorder.onInterruption = { [weak self] in self?.cancel("録音が中断されました。") }
        #endif
        load()
    }

    func load() {
        guard let config else { return }
        failed = false
        web?.load(URLRequest(url: config.web))
    }

    func changePhase(_ phase: ScenePhase) {
        active = phase == .active
        #if !PHRABIT_TABS_DEVICE_ONLY && !PHRABIT_GUEST_OWNER_VOICE
        if !active { explanationUntil = 0; explanationID = nil }
        #endif
        if active {
            openFromControl()
        } else if phase == .background {
            pendingUntil = 0
            cancel()
        }
    }

    func openFromControl() {
        guard CaptureLaunchRequest.consume(), !loggingIn, operation == nil, !failed else { return }
        pendingUntil = ProcessInfo.processInfo.systemUptime + 5
        requestTranslationTab()
    }

    private func requestTranslationTab() {
        guard active, pendingUntil > ProcessInfo.processInfo.systemUptime, config?.permits(web?.url) == true else { return }
        web?.evaluateJavaScript("window.dispatchEvent(new Event('phrabit:iphone-open'))")
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == true && config?.permits(action.request.url) == true ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        pageID = UUID()
        #if PHRABIT_ACCOUNT_PILOT
        accountPrompt = nil
        finishAccountPrompt()
        #endif
        #if !PHRABIT_TABS_DEVICE_ONLY && !PHRABIT_GUEST_OWNER_VOICE
        explanationUntil = 0
        explanationID = nil
        #endif
        context = nil
        cancel()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        requestTranslationTab()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        #if PHRABIT_ACCOUNT_PILOT
        pageID = UUID()
        accountPrompt = nil
        finishAccountPrompt()
        #endif
        context = nil
        pendingUntil = 0
        cancel()
        failed = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { webViewWebContentProcessDidTerminate(webView) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        webViewWebContentProcessDidTerminate(webView)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let config, message.webView === web, message.frameInfo.isMainFrame,
              config.permits(message.frameInfo.request.url), config.permits(web?.url) else {
            replyHandler(nil, "origin")
            return
        }
        if message.name == "phrabitTap" {
            #if !PHRABIT_TABS_DEVICE_ONLY && !PHRABIT_GUEST_OWNER_VOICE
            if message.body as? String == "explanation", explanationAvailable, explanationID == nil {
                explanationUntil = ProcessInfo.processInfo.systemUptime + 10
            }
            #endif
            if active, onTranslationTab {
                switch message.body as? String {
                case "start": begin()
                #if !PHRABIT_TABS_DEVICE_ONLY
                case "stop": stop()
                #endif
                default: break
                }
            }
            replyHandler(true, nil)
            return
        }
        guard message.name == "phrabitApp", let data = message.body as? [String: String] else {
            replyHandler(nil, "invalid")
            return
        }
        #if !PHRABIT_TABS_DEVICE_ONLY && !PHRABIT_GUEST_OWNER_VOICE
        if data["action"] == "explanation" {
            let deadline = explanationUntil
            explanationUntil = 0
            guard explanationAvailable, explanationID == nil, deadline > ProcessInfo.processInfo.systemUptime,
                  data.count == 3, let accountId = data["accountId"], let body = data["body"] else {
                replyHandler(nil, "unavailable")
                return
            }
            let identifier = UUID()
            explanationID = identifier
            Task {
                defer { if explanationID == identifier { explanationID = nil } }
                let client = GuestBetaTranslation(provider: AppleGuestAttest(), store: betaStore,
                                                  consent: { [weak self] in
                    self?.explanationID == identifier && self?.explanationAvailable == true
                }, exchange: config.exchange)
                do {
                    let proof = try await client.explanationProof(accountId: accountId, body: body)
                    guard explanationID == identifier, explanationAvailable else { throw CancellationError() }
                    replyHandler(proof, nil)
                } catch {
                    replyHandler(nil, "unavailable")
                }
            }
            return
        }
        #if PHRABIT_ACCOUNT_PILOT
        if data["action"] == "account" {
            guard active, operation == nil, !loggingIn, !askConsent, !failed, data.count == 3,
                  let nonce = data["nonce"], nonce.range(of: #"\A[0-9a-f]{64}\z"#, options: .regularExpression) != nil,
                  let purpose = data["purpose"], ["login", "confirm", "linked"].contains(purpose) else {
                replyHandler(nil, "unavailable")
                return
            }
            explanationUntil = 0
            explanationID = nil
            pendingUntil = 0
            loggingIn = true
            let prompt = AccountPrompt(page: pageID, nonce: nonce, purpose: purpose, reply: replyHandler)
            accountReply = prompt
            accountPrompt = prompt
            return
        }
        #endif
        if data["action"] == "login" || data["action"] == "revoke" {
            explanationUntil = 0
            explanationID = nil
        }
        #endif
        if data["action"] == "login" {
            guard active, operation == nil, !loggingIn, let raw = data["url"], let url = config.loginURL(raw) else {
                replyHandler(nil, "unavailable")
                return
            }
            loggingIn = true
            pendingUntil = 0
            let page = pageID
            Task {
                defer { loggingIn = false }
                let callback: URL
                do {
                    callback = try await browser.open(url)
                } catch is CancellationError {
                    replyHandler(["failure": "cancelled"], nil)
                    return
                } catch {
                    replyHandler(["failure": "browser"], nil)
                    return
                }
                await waitForForeground(page)
                guard !Task.isCancelled, page == pageID, config.permits(web?.url) else {
                    replyHandler(["failure": "page"], nil)
                    return
                }
                guard active else {
                    replyHandler(["failure": "resume"], nil)
                    return
                }
                switch CaptureAuthConfiguration.checkCallback(callback) {
                case .success(let code):
                    replyHandler(code, nil)
                case .failure(let reason):
                    replyHandler(["failure": reason.rawValue], nil)
                }
            }
            return
        }
        if data["action"] == "revoke" {
            #if PHRABIT_GUEST_OWNER_VOICE
            trial = nil
            showTicket = false
            #endif
            #if !PHRABIT_TABS_DEVICE_ONLY
            UserDefaults.standard.removeObject(forKey: consentKey)
            #endif
            pendingUntil = 0
            cancel()
        } else if let identifier = data["context"], UUID(uuidString: identifier) != nil {
            switch data["action"] {
            case "ready":
                guard onTranslationTab, let language = GuestBetaTranslation.Target(rawValue: data["target"] ?? "") else {
                    replyHandler(nil, "tab")
                    return
                }
                if context != identifier || target != language { cancel() }
                context = identifier
                target = language
                if active, pendingUntil > ProcessInfo.processInfo.systemUptime { begin() }
            case "leave" where context == identifier:
                context = nil
                cancel()
            case "cancel" where context == identifier:
                cancel()
            default: break
            }
        }
        replyHandler(true, nil)
    }

    private var onTranslationTab: Bool {
        guard config?.permits(web?.url) == true, let path = web?.url?.path else { return false }
        return ["", "/", "/add"].contains(path)
    }

    private func emit(_ phase: String, _ values: [String: String] = [:]) {
        guard let context, onTranslationTab else { return }
        var payload = values
        payload["context"] = context
        payload["phase"] = phase
        web?.callAsyncJavaScript("window.dispatchEvent(new CustomEvent('phrabit:iphone-capture',{detail:payload}));",
                                 arguments: ["payload": payload], in: nil, in: .page, completionHandler: nil)
    }

    private func begin() {
        pendingUntil = 0
        guard active, context != nil, operation == nil, !loggingIn, onTranslationTab else { return }
        #if !PHRABIT_TABS_DEVICE_ONLY
        guard !microphoneDenied else { return }
        #endif
        #if !PHRABIT_TABS_DEVICE_ONLY && !PHRABIT_GUEST_OWNER_VOICE
        explanationUntil = 0
        explanationID = nil
        #endif
        #if PHRABIT_GUEST_OWNER_VOICE
        guard !showTicket else { return }
        guard trialReady else {
            trial = nil
            showTicket = true
            return
        }
        #endif
        operation = UUID()
        #if PHRABIT_TABS_DEVICE_ONLY
        askConsent = true
        #else
        emit("preparing")
        if consent { start() } else { askConsent = true }
        #endif
    }

    #if PHRABIT_TABS_DEVICE_ONLY
    func verifyKey() {
        guard let identifier = operation, active, onTranslationTab, let config, task == nil else { cancel(); return }
        verifying = true
        task = Task {
            let client = GuestBetaTranslation(provider: AppleGuestAttest(),
                                              store: KeychainGuestAttestKeyStore(scope: .firstEnrollmentProbe),
                                              consent: { [weak self] in
                self?.operation == identifier && self?.onTranslationTab == true
            }, exchange: config.exchange)
            let result: String
            do {
                try await client.verifyExistingKey()
                result = "同じキーで再確認できました。録音・翻訳はしていません。"
            } catch GuestDeviceCheckError.unsupportedKeyState {
                result = "登録済みのキーが見つかりません。新規登録はしていません。"
            } catch is URLError {
                result = "検証先と通信できませんでした。キーは変更していません。"
            } catch {
                result = "署名を確認できませんでした。キーは変更していません。"
            }
            guard operation == identifier, !Task.isCancelled else { return }
            task = nil
            operation = nil
            verifying = false
            checkResult = result
            setupCompleted = true
        }
    }
    #else
    func accept() {
        guard let identifier = operation, let config else { return }
        #if PHRABIT_GUEST_OWNER_VOICE
        UserDefaults.standard.set(config.api.absoluteString, forKey: consentKey)
        start()
        #else
        task = Task {
            let client = GuestBetaTranslation(provider: AppleGuestAttest(), store: betaStore,
                                              consent: { [weak self] in
                self?.operation == identifier && self?.onTranslationTab == true
            }, exchange: config.exchange)
            do {
                let key = try await client.prepareWithoutAudio()
                guard operation == identifier, !Task.isCancelled else { return }
                guard active, onTranslationTab else { cancel(); return }
                let marker = try config.betaConsentMarker(for: key)
                UserDefaults.standard.set(marker, forKey: consentKey)
                start()
            } catch {
                guard operation == identifier else { return }
                if case GuestDeviceCheckError.unsupportedKeyState = error {
                    cancel("このテストは登録済みの端末専用です。録音していません。アプリを削除せず、メニューからお問い合わせください。")
                } else if error is URLError {
                    cancel("通信が途切れました。接続を確認してもう一度お試しください。録音はしていません。")
                } else {
                    cancel("端末を確認できませんでした。アプリは削除しないでください。録音はしていません。")
                }
            }
        }
        #endif
    }

    private func start() {
        guard let identifier = operation else { return }
        task = Task {
            do {
                try await recorder.start(maximumDuration: 14.8, authorized: {
                    self.operation == identifier && self.consent && self.onTranslationTab
                })
                recording = true
                emit("recording")
            } catch AudioRecorder.RecordingError.permissionDenied {
                guard operation == identifier else { return }
                cancel()
                microphoneDenied = true
            } catch {
                if operation == identifier { cancel("録音を開始できません。通話などが終わってから、もう一度お試しください。") }
            }
        }
    }

    private func stop() {
        guard let identifier = operation, let config, let target, recording else { return }
        guard consent else {
            #if !PHRABIT_GUEST_OWNER_VOICE
            cancel()
            #endif
            return
        }
        recording = false
        let data: Data
        do {
            let file = try recorder.stop()
            defer { recorder.discard(file) }
            guard recorder.completedDurationMilliseconds < 14_800 else {
                cancel("14.8秒で停止しました。音声は送信していません。")
                return
            }
            data = try Data(contentsOf: file)
        } catch {
            cancel("もう少し長く話してください。音声は送信していません。")
            return
        }
        let duration = recorder.completedDurationMilliseconds
        emit("sending")
        task = Task {
            #if PHRABIT_GUEST_OWNER_VOICE
            guard operation == identifier, consent, onTranslationTab, !Task.isCancelled else { return }
            guard let client = trial, client.ready else {
                cancel("試験枠が終了しました。音声は送信していません。")
                return
            }
            trial = nil
            do {
                let result = try await client.submit(audio: data, durationMilliseconds: duration,
                                                     language: target == .chinese ? .chinese : .english, sessionID: identifier)
                guard operation == identifier, consent, onTranslationTab else { return }
                emit("result", ["source": result.sourceText, "text": result.targetText,
                                "language": target.rawValue, "reading": result.reading ?? ""])
                operation = nil
                task = nil
            } catch {
                if operation == identifier { cancel("音声翻訳を完了できませんでした。再送せず試験枠を確認してください。") }
            }
            #else
            let client = GuestBetaTranslation(provider: AppleGuestAttest(), store: betaStore,
                                              consent: { [weak self] in
                self?.operation == identifier && self?.consent == true && self?.onTranslationTab == true
            }, exchange: config.exchange)
            do {
                let result = try await client.submitStoppedRecording(data, milliseconds: duration, target: target, sessionID: identifier)
                guard operation == identifier else { return }
                emit("result", ["source": result.sourceText, "text": result.targetText,
                                "language": result.targetLanguage, "reading": result.reading ?? "",
                                "remaining": String(result.remaining),
                                "resetAt": ISO8601DateFormatter().string(from: result.resetAt)])
                operation = nil
                task = nil
            } catch {
                guard operation == identifier else { return }
                switch error {
                case let failure as GuestBetaTranslation.Failure: cancel(failure.message)
                case GuestDeviceCheckError.confirmationRequired:
                    cancel("端末登録の結果を確認できません。アプリを削除せず、お問い合わせください。")
                case GuestDeviceCheckError.unsupported: cancel("この端末では音声翻訳を利用できません。")
                case is URLError: cancel("通信が途切れました。自動で再送はしません。")
                case is CancellationError: cancel()
                default: cancel("音声翻訳を完了できませんでした。")
                }
            }
            #endif
        }
    }

    #endif

    func cancel(_ message: String? = nil) {
        guard operation != nil else { return }
        operation = nil
        task?.cancel()
        task = nil
        askConsent = false
        #if PHRABIT_TABS_DEVICE_ONLY
        verifying = false
        #else
        recording = false
        recorder.cancel()
        if let message { emit("error", ["message": message]) } else { emit("cancelled") }
        #endif
    }
}
