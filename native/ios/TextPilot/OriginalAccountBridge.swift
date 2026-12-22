import WebKit
import UIKit

@MainActor
final class OriginalAccountBridge: NSObject, WKScriptMessageHandlerWithReply {
    private weak var web: WKWebView?
    private let available: () -> Bool
    private let configuration = GuestTabsConfiguration()
    private let browser = CaptureBrowserLogin()
    private var ticket: (action: String, page: URL, until: ContinuousClock.Instant)?
    private var signing: UUID?
    private var login: UUID?

    init(web: WKWebView, available: @escaping () -> Bool) {
        self.web = web
        self.available = available
        super.init()
        let controller = web.configuration.userContentController
        controller.addScriptMessageHandler(self, contentWorld: .page, name: "phrabitApp")
        controller.addScriptMessageHandler(self, contentWorld: .defaultClient, name: "phrabitAccountTap")
        let gestures = """
        document.addEventListener("click", event => {
          if (!event.isTrusted || document.visibilityState !== "visible" ||
              document.documentElement.dataset.phrabitStudy !== "26.1") return;
          const button = event.target.closest("button:enabled");
          if (!button || button.closest("[inert]")) return;
          const action = button.dataset.phrabitLogin === "google" ? "login" :
            ["add", "retry"].includes(button.dataset.phrabitExplain) ? "explanation" : null;
          if (action) window.webkit.messageHandlers.phrabitAccountTap.postMessage(action).catch(() => {});
        }, true);
        """
        controller.addUserScript(WKUserScript(source: gestures, injectionTime: .atDocumentStart,
                                             forMainFrameOnly: true, in: .defaultClient))
    }

    func interrupt(navigation: Bool = false) {
        ticket = nil
        signing = nil
        if navigation { login = nil }
    }

    private var page: URL? {
        guard available(), let web, web.window != nil, !web.isLoading, let url = web.url,
              let configuration, configuration.permits(url), let root = StudyRoute.root(.main),
              configuration.web.host == root.host,
              StudyRoute.permits(url, root: root, login: false) else { return nil }
        return url
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let page, let configuration, message.webView === web, message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == "https", message.frameInfo.securityOrigin.host == page.host,
              signing == nil, login == nil else { replyHandler(nil, "unavailable"); return }
        if message.name == "phrabitAccountTap" {
            ticket = nil
            guard let action = message.body as? String, ["login", "explanation"].contains(action)
            else { replyHandler(nil, "invalid"); return }
            ticket = (action, page, .now.advanced(by: .seconds(10)))
            replyHandler(true, nil)
            return
        }
        let approval = ticket
        ticket = nil
        guard message.name == "phrabitApp", let data = message.body as? [String: String],
              let approval, approval.page == page, approval.until > .now, data["action"] == approval.action
        else { replyHandler(nil, "unavailable"); return }
        let identifier = UUID()
        if approval.action == "login" {
            guard data.count == 2, let raw = data["url"], let url = configuration.loginURL(raw)
            else { replyHandler(nil, "invalid"); return }
            login = identifier
            Task {
                defer { if login == identifier { login = nil } }
                do {
                    let callback = try await browser.open(url)
                    for _ in 0..<20 where login == identifier && self.page == nil {
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    guard login == identifier, self.page == page else {
                        replyHandler(["failure": "page"], nil)
                        return
                    }
                    switch CaptureAuthConfiguration.checkCallback(callback) {
                    case .success(let code): replyHandler(code, nil)
                    case .failure(let reason): replyHandler(["failure": reason.rawValue], nil)
                    }
                } catch is CancellationError {
                    replyHandler(["failure": "cancelled"], nil)
                } catch {
                    replyHandler(["failure": "browser"], nil)
                }
            }
            return
        }
        guard data.count == 3, let accountId = data["accountId"], let body = data["body"]
        else { replyHandler(nil, "invalid"); return }
        signing = identifier
        Task {
            defer { if signing == identifier { signing = nil } }
            let client = GuestBetaTranslation(provider: AppleGuestAttest(),
                store: KeychainGuestAttestKeyStore(scope: .textPilot), consent: { [weak self] in
                    self?.signing == identifier && self?.page == page
                }, exchange: configuration.exchange)
            do {
                let proof = try await client.explanationProof(accountId: accountId, body: body)
                guard signing == identifier, self.page == page else { throw CancellationError() }
                replyHandler(proof, nil)
            } catch {
                replyHandler(nil, "unavailable")
            }
        }
    }
}
