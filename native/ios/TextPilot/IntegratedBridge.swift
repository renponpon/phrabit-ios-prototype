#if PHRABIT_DAILY_BETA && PHRABIT_SPEECH_STREAM
import UIKit
import WebKit

@MainActor
final class IntegratedBridge: NSObject, WKScriptMessageHandlerWithReply {
    private weak var web: WKWebView?
    private let allowed: (URL) -> Bool
    private let online: () -> DailyTransport?
    private let approved: (String) -> Bool
    private var active = false
    private var ticket: (action: String, source: String, page: URL, time: ContinuousClock.Instant)?
    private var home: (id: UUID, language: String)?
    private var recording: UUID?
    private var generation = UUID()
    #if PHRABIT_INTEGRATED_STUDY
    var settings: (() -> Void)?
    private var recent: (id: UUID, source: String, target: String)?
    private var explaining = false
    #endif
    private lazy var session = IntegratedSession(stillActive: { [weak self] in self?.validPage != nil },
        online: self.online, emit: { [weak self] fields in self?.deliver(fields) })

    init(web: WKWebView, allowsTestURL: @escaping (URL) -> Bool,
         permitsTerraForText: @escaping (String) -> Bool = { _ in false },
         online: @escaping () -> DailyTransport? = { nil }) {
        self.web = web
        self.allowed = allowsTestURL
        self.approved = permitsTerraForText
        self.online = online
        super.init()
        let controller = web.configuration.userContentController
        controller.addScriptMessageHandler(self, contentWorld: .page, name: "phrabitIntegrated")
        controller.addScriptMessageHandler(self, contentWorld: .defaultClient, name: "phrabitChosen")
        controller.addUserScript(WKUserScript(source: Self.gesture, injectionTime: .atDocumentStart,
                                               forMainFrameOnly: true, in: .defaultClient))
    }

    private static let gesture = """
    document.addEventListener('click', event => {
      if (document.documentElement.dataset.phrabitStudy !== "24.1") return;
      if (!event.isTrusted || document.visibilityState !== 'visible') return;
      const button = event.target.closest('button:enabled');
      if (!button || button.closest('[inert]')) return;
      const action = button.dataset.phrabitSettings === 'open' ? 'settings'
        : button.dataset.phrabitStudy ? 'study'
        : button.dataset.phrabitSubmit === 'text' ? 'translate'
        : button.dataset.phrabitInput === 'start' ? 'start' : null;
      if (!action) return;
      const inputs = Array.from(document.querySelectorAll('textarea')).filter(input => input.getClientRects().length);
      if (['translate','start'].includes(action) && inputs.length !== 1) return;
      const source = action === 'translate' ? inputs[0].value.trim() : action === 'study' ? button.dataset.phrabitStudy : '';
      window.webkit.messageHandlers.phrabitChosen.postMessage({ action, source }).catch(() => {});
    }, true);
    """

    private var validPage: URL? {
        guard active, UIApplication.shared.applicationState == .active, let web, web.window != nil,
              let url = web.url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil, allowed(url)
        else { return nil }
        return url
    }

    func setActive(_ value: Bool) {
        active = value
        if !value {
            generation = UUID()
            ticket = nil
            recording = nil
            home = nil
            session.interrupt()
            #if PHRABIT_INTEGRATED_STUDY
            recent = nil
            explaining = false
            #endif
        }
    }

    func detach() {
        setActive(false)
        let controller = web?.configuration.userContentController
        controller?.removeScriptMessageHandler(forName: "phrabitIntegrated", contentWorld: .page)
        controller?.removeScriptMessageHandler(forName: "phrabitChosen", contentWorld: .defaultClient)
        web = nil
    }

    func receiveAuthenticatedShortcut(_ request: ContinuousClock.Instant) {
        guard let page = validPage, ["/", "/add"].contains(page.path), let home, home.language == "ja",
              recording == nil, UserDefaults.standard.bool(forKey: TrialLaunch.optIn),
              request.duration(to: .now) < .seconds(5) else { return }
        recording = home.id
        let token = generation
        Task { [weak self] in
            guard let self, self.generation == token, self.recording == home.id else { return }
            guard self.validPage == page, request.duration(to: .now) < .seconds(5) else {
                self.recording = nil
                return
            }
            do {
                try await self.session.startInput(id: home.id, language: "ja", fromAuthenticatedShortcut: true)
            } catch {
                if token == self.generation { self.recording = nil }
            }
        }
    }

    private func deliver(_ fields: [String: Any]) {
        guard validPage != nil, let id = fields["id"] as? String, let capture = UUID(uuidString: id),
              capture == recording, let phase = fields["phase"] as? String else { return }
        if ["transcript", "error", "cancelled"].contains(phase) { recording = nil }
        web?.callAsyncJavaScript("window.dispatchEvent(new CustomEvent('phrabit:integrated-input',{ detail: fields }));",
                                  arguments: ["fields": fields], in: nil, in: .page, completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let page = validPage, message.webView === web, message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == "https",
              message.frameInfo.securityOrigin.host == page.host,
              let body = message.body as? [String: String], let action = body["action"] else {
            replyHandler(nil, "inactive")
            return
        }
        if message.name == "phrabitChosen" {
            ticket = nil
            guard let text = body["source"], text.utf16.count <= 500, ["start", "translate", "study", "settings"].contains(action) else {
                replyHandler(nil, "invalid")
                return
            }
            ticket = (action, text, page, .now)
            replyHandler(true, nil)
            return
        }
        guard message.name == "phrabitIntegrated" else { replyHandler(nil, "invalid"); return }
        #if PHRABIT_INTEGRATED_STUDY
        if action == "status" {
            replyHandler(online() != nil, nil)
            return
        }
        if action == "settings" {
            defer { ticket = nil }
            guard ticket?.action == action, ticket?.page == page, let time = ticket?.time,
                  time.duration(to: .now) < .seconds(1), recording == nil else { replyHandler(nil, "tap"); return }
            replyHandler(true, nil)
            settings?()
            return
        }
        #endif
        guard let raw = body["id"], let id = UUID(uuidString: raw) else {
            replyHandler(nil, "invalid")
            return
        }
        if action == "ready", ["/", "/add"].contains(page.path), let language = body["language"] {
            home = (id, language)
            replyHandler(true, nil)
            return
        }
        if action == "cancel" || action == "leave" {
            if action == "leave", home?.id == id { home = nil }
            if recording == id { session.cancelInput(id: id); recording = nil }
            replyHandler(true, nil)
            return
        }
        let consent = ticket
        ticket = nil
        guard ["/", "/add", "/conversation"].contains(page.path) else { replyHandler(nil, "page"); return }
        if action == "stop" {
            guard recording == id else { replyHandler(nil, "inactive"); return }
        } else {
            guard let consent, consent.page == page, consent.action == action,
                  consent.time.duration(to: .now) < .seconds(1), recording == nil else {
                replyHandler(nil, "tap")
                return
            }
        }
        let token = generation
        Task { [weak self] in
            guard let self, token == self.generation, self.validPage == page else {
                replyHandler(nil, "inactive")
                return
            }
            do {
                switch action {
                case "start":
                    guard self.recording == nil, body["language"] == "ja" else { throw IntegratedSession.Issue.unavailable }
                    self.recording = id
                    try await self.session.startInput(id: id, language: "ja", fromAuthenticatedShortcut: false)
                    replyHandler(true, nil)
                case "stop":
                    try await self.session.stopInput(id: id)
                    replyHandler(true, nil)
                case "translate":
                    guard let source = consent?.source, source == body["source"] else { throw IntegratedSession.Issue.invalid }
                    #if PHRABIT_INTEGRATED_STUDY
                    guard !self.explaining else { throw IntegratedSession.Issue.unavailable }
                    self.recent = nil
                    #endif
                    let allowed = body["route"] == "preferTerra" && body["direction"] == "ja-to-zh" && self.approved(source)
                    let result = try await self.session.submit(body, confirmedText: source, permitsTerra: allowed)
                    guard token == self.generation, self.validPage == page else { throw IntegratedSession.Issue.interrupted }
                    #if PHRABIT_INTEGRATED_STUDY
                    if allowed, result["engine"] == "terra", let target = result["text"] {
                        self.recent = (id, source, target)
                    }
                    #endif
                    replyHandler(result, nil)
                #if PHRABIT_INTEGRATED_STUDY
                case "study":
                    guard let last = self.recent, last.id == id, consent?.source == raw, body.count == 4,
                          last.source == body["source"], last.target == body["target"],
                          self.approved(last.source), let service = self.online() as? DailyConnection,
                          !self.explaining else { throw IntegratedSession.Issue.invalid }
                    self.recent = nil
                    self.explaining = true
                    defer { if self.generation == token { self.explaining = false } }
                    var result = try await service.lesson(last.source, target: last.target)
                    guard self.generation == token, self.validPage != nil else { throw IntegratedSession.Issue.interrupted }
                    result["id"] = raw
                    replyHandler(result, nil)
                #endif
                default: throw IntegratedSession.Issue.invalid
                }
            } catch {
                if action == "start", token == self.generation, self.recording == id { self.recording = nil }
                replyHandler(nil, "unavailable")
            }
        }
    }
}
#endif
