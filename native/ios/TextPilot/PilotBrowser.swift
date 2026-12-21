import Foundation

enum PilotOrigin {
    #if PHRABIT_DAILY_BETA
    static let marker = "phrabit-daily-zh-v1"
    #else
    static let marker = "phrabit-fixed-zh-once-v1"
    #endif

    static func page(host: String) -> URL? {
        guard host.range(of: #"\Aphrabit-text-pilot-[a-z0-9]{6,16}-renponpons-projects\.vercel\.app\z"#,
                         options: .regularExpression) != nil, host.utf8.count <= 74 else { return nil }
        return URL(string: "https://" + host + "/pilot.html")
    }

    static func permits(_ url: URL, page: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host else { return false }
        return host == page.host || host == "vercel.com" || host == "www.vercel.com"
    }
}

#if os(iOS)
import WebKit
import Combine

@MainActor
final class PilotBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    enum Failure: Error { case login, closed, unexpected }
    @Published private(set) var ready = false
    @Published private(set) var message = ""
    let page: URL?
    let web: WKWebView
    private let world = WKContentWorld.world(name: "PhrabitTerraMock")
    private var current: WKNavigation?
    private var closed = false
    private var documentAccepted = false
    private var revision = UUID()
    var onTranslation: ((String) -> Void)?
    private var pendingID: String?
    private var previewText: String?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === web, message.frameInfo.isMainFrame, message.name == "translation",
              let page, ready, web.url == page, !web.isLoading, !closed, message.frameInfo.request.url == page,
              let body = message.body as? [String:String], body.count == 2,
              let id = pendingID, body["requestId"] == id, previewText == nil, let text = body["text"],
              TrialTextResult(requestId: id, text: text, reading: nil).isValid(for: "zh") else { return }
        previewText = text
        onTranslation?(text)
    }

    override init() {
        let host = Bundle.main.object(forInfoDictionaryKey: "PhrabitTextPilotHost") as? String
        page = Bundle.main.bundleIdentifier == "com.phrabit.accounts" ? PilotOrigin.page(host: host ?? "") : nil
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
    }

    func open() {
        guard !closed else { return }
        guard let page else { message = "検証先が設定されていません。"; return }
        reset("接続しています…")
        current = web.load(URLRequest(url: page, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
    }

    func close() {
        closed = true
        current = nil
        reset("")
        web.stopLoading()
        let store = web.configuration.websiteDataStore
        if !store.isPersistent {
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        }
    }

    private func reset(_ text: String) {
        pendingID = nil
        previewText = nil
        revision = UUID()
        ready = false
        documentAccepted = false
        message = text
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard !closed, let page, let url = action.request.url, action.targetFrame != nil,
              PilotOrigin.permits(url, page: page) else {
            if action.targetFrame?.isMainFrame == true { reset("許可された画面以外への移動を中止しました。") }
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard let page, let http = response.response as? HTTPURLResponse,
              let url = http.url, PilotOrigin.permits(url, page: page) else { return .cancel }
        if response.isForMainFrame {
            documentAccepted = url == page && http.statusCode == 200 && http.mimeType == "text/html"
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        current = navigation
        reset("画面を確認しています…")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !closed, let navigation, navigation === current, let page else { return }
        guard documentAccepted, web.url == page else {
            message = web.url?.host == page.host ? "ログイン後に「接続し直す」を押してください。" :
                "Vercelにメールでログインしてください。二段階認証には認証アプリのコードを使います。"
            return
        }
        let token = revision
        Task {
            guard token == revision, web.url == page else { return }
            let valid = try? await web.callAsyncJavaScript(
                "return location.href === expected && !!document.getElementById(marker)",
                arguments: ["expected": page.absoluteString, "marker": PilotOrigin.marker], in: nil, contentWorld: world)
            guard token == revision, web.url == page else { return }
            ready = valid as? Bool == true
            message = ready ? "本人用の検証先に接続しました。" : "検証ページを確認できませんでした。"
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if navigation === current { reset("通信が中断されました。接続し直してください。") }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if navigation === current { reset("ログインまたは通信を確認してください。") }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        reset("接続が終了しました。接続し直してください。")
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func send(_ path: String, body: Data, headers: [String:String], expected: Int) async throws -> Data {
        try Task.checkCancellation()
        guard ready, let page, web.url == page, !web.isLoading else { throw Failure.login }
        guard (1...2048).contains(body.count), let value = String(data: body, encoding: .utf8) else {
            throw Failure.unexpected
        }
        let token = revision
        #if !PHRABIT_VOICE_PILOT
        let streaming = path == TrialTextGateway.path
        let controller = web.configuration.userContentController
        if streaming {
            guard pendingID == nil, let fields = try? JSONDecoder().decode([String:String].self, from: body),
                  let id = fields["requestId"], UUID(uuidString: id) != nil else { throw Failure.unexpected }
            pendingID = id
            previewText = nil
            controller.add(self, contentWorld: world, name: "translation")
        }
        defer {
            if streaming {
                controller.removeScriptMessageHandler(forName: "translation", contentWorld: world)
                pendingID = nil
                previewText = nil
            }
        }
        #endif
        var arguments: [String:Any] = ["expected":page.absoluteString, "path":path, "body":value, "headers":headers]
        #if PHRABIT_DAILY_BETA
        arguments["dailyBeta"] = true
        #if PHRABIT_INTEGRATED_STUDY
        arguments["studyBuild"] = true
        #endif
        #elseif PHRABIT_VOICE_PILOT
        arguments["voiceSamples"] = PilotSentence.samples
        #endif
        let result: Any?
        do {
            result = try await web.callAsyncJavaScript(Self.exchange, arguments: arguments, in: nil, contentWorld: world)
        } catch {
            try Task.checkCancellation()
            #if PHRABIT_VOICE_PILOT
            if path == TrialTextGateway.path { throw VoiceDeliveryIssue.bridge }
            #endif
            throw error
        }
        try Task.checkCancellation()
        guard token == revision, ready, web.url == page else { throw Failure.login }
        guard let reply = result as? [String:Any], let status = reply["status"] as? Int else {
            #if PHRABIT_VOICE_PILOT
            if path == TrialTextGateway.path { throw VoiceDeliveryIssue.bridge }
            #endif
            throw Failure.unexpected
        }
        #if PHRABIT_VOICE_PILOT
        if path == TrialTextGateway.path {
            if let code = reply["issue"] as? String {
                throw VoiceDeliveryIssue(rawValue: code) ?? VoiceDeliveryIssue.bridge
            }
            if status == 422 { throw VoiceDeliveryIssue.quality }
            if status != expected { throw VoiceDeliveryIssue.server }
        }
        #endif
        if status == 503 { throw Failure.closed }
        guard status == expected, let data = reply["data"] as? String,
              (1...2048).contains(data.utf8.count) else { throw Failure.unexpected }
        let bytes = Data(data.utf8)
        #if !PHRABIT_VOICE_PILOT
        if streaming {
            let final = try JSONDecoder().decode(TrialTextResult.self, from: bytes)
            guard final.requestId == pendingID, previewText == nil || previewText == final.text else {
                throw Failure.unexpected
            }
        }
        #endif
        return bytes
    }

    private static let exchange = #"""
    const daily = typeof dailyBeta !== "undefined" && dailyBeta === true;
    if (location.href !== expected || !document.getElementById(daily ? "phrabit-daily-zh-v1" : "phrabit-fixed-zh-once-v1") ||
        (daily && path === "/api/beta/challenge") ||
        !["/api/ios/guest/challenge","/api/ios/guest/device-check",
          "/api/beta/challenge","/api/beta/translate"].includes(path)) throw Error("origin");
    const payload = JSON.parse(body);
    const fields = Object.keys(payload).sort().join();
    const integrated = daily && typeof studyBuild !== "undefined" && studyBuild === true;
    const lesson = integrated && path === "/api/beta/translate" && Object.hasOwn(payload,"studyTarget");
    if (lesson && (typeof payload.studyTarget !== "string" || payload.studyTarget.length > 80 ||
        !/\p{Script=Han}/u.test(payload.studyTarget) || /[^\p{Script=Han} ，。！？、：；“”‘’（）,.?!]/u.test(payload.studyTarget)))
        throw Error("target");
    const allowed = lesson ? "language,requestId,studyTarget,text" : path === "/api/beta/translate" ? "language,requestId,text" :
        path === "/api/beta/challenge" ? "requestId" :
        path.endsWith("/challenge") ? "keyHash,purpose" : "challengeId,keyHash,proof";
    if (fields !== allowed || (path === "/api/ios/guest/challenge" && payload.purpose !== "device-check"))
        throw Error("fields");
    const outgoing = {"Content-Type":"application/json","Accept":"application/json"};
    if (daily && path === "/api/ios/guest/challenge") outgoing["X-Phrabit-Build"] = integrated ? "25.1" : "22.1";
    const voice = daily || (typeof voiceSamples !== "undefined" && Array.isArray(voiceSamples));
    if ((path === "/api/beta/challenge" || (voice && path === "/api/ios/guest/challenge")) &&
        headers["X-Device-Challenge"] !== undefined) {
        if (!/^[a-f0-9]{64}$/.test(headers["X-Device-Challenge"])) throw Error("challenge");
        outgoing["X-Device-Challenge"] = headers["X-Device-Challenge"];
    }
    if (path === "/api/beta/translate") {
        const dailyAllowed = daily && typeof payload.text === "string" && payload.text.length <= 48 &&
            payload.text.trim() === payload.text && payload.text.normalize("NFC") === payload.text &&
            /[\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Han}]/u.test(payload.text) &&
            !/[^\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Han}ー々0-9０-９ 　、。？！?!・「」『』（）,.]/u.test(payload.text) &&
            !/\d{5}|パスワード|暗証番号|認証コード|クレジットカード|電話番号|メールアドレス|マイナンバー/u.test(payload.text.normalize("NFKC").replace(/[ 　、。・,.]/gu,""));
        if ((daily ? !dailyAllowed : voice ? !voiceSamples.includes(payload.text) : payload.text !== "この授業は途中からでも参加できますか？") ||
            payload.language !== "zh" ||
            !/^[a-f0-9]{64}$/.test(headers["X-Device-Challenge"]) ||
            !/^[a-zA-Z0-9+/]{1,1366}={0,2}$/.test(headers["X-Device-Proof"] ?? "")) throw Error("sample");
        outgoing["X-Device-Challenge"] = headers["X-Device-Challenge"];
        outgoing["X-Device-Proof"] = headers["X-Device-Proof"];
        if (!voice) outgoing.Accept = "application/x-ndjson";
    }
    const target = new URL(path, expected).href;
    const send = () => fetch(target, {method:"POST", body, headers:outgoing, mode:"same-origin",
        credentials:"same-origin", redirect:"error", cache:"no-store", referrerPolicy:"no-referrer",
        signal:AbortSignal.timeout(path === "/api/beta/translate" ? 20000 : 12000)});
    if (voice && path === "/api/beta/translate") {
        let stage = "network";
        try {
            const result = await send();
            if (result.url !== target || result.redirected ||
                result.headers.get("content-type")?.split(";")[0] !== "application/json")
                return {status:0,issue:"format"};
            if (result.status !== 200) return {status:result.status};
            stage = "interrupted";
            const reader = result.body.getReader();
            const decoder = new TextDecoder("utf-8",{fatal:true});
            let size = 0, data = "";
            while (true) {
                const part = await reader.read();
                if (part.done) break;
                size += part.value.length;
                if (size > 2048) { await reader.cancel(); return {status:0,issue:"format"}; }
                data += decoder.decode(part.value,{stream:true});
            }
            data += decoder.decode();
            if (!data.trimEnd().endsWith("}")) return {status:0,issue:"interrupted"};
            stage = "format";
            const final = JSON.parse(data);
            if (lesson) {
                if (Object.keys(final).sort().join() !== "meaning,reply,requestId,usage" ||
                    final.requestId !== payload.requestId ||
                    ![final.usage,final.reply,final.meaning].every(field=>typeof field==="string" && field.trim() &&
                      field.length<=90 && !/[\p{C}\p{Zl}\p{Zp}<>【】]/u.test(field)))
                    return {status:0,issue:"format"};
                return {status:result.status,data};
            }
            if (Object.keys(final).sort().join() !== "reading,requestId,text" ||
                typeof final.text !== "string" || final.text.length > 512 ||
                !/\p{Script=Han}/u.test(final.text) ||
                /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Script=Hiragana}\p{Script=Katakana}]/u.test(final.text))
                return {status:0,issue:"format"};
            if (final.requestId !== payload.requestId) return {status:0,issue:"binding"};
            if (typeof final.reading !== "string" || !final.reading.trim() || final.reading.length > 512)
                return {status:0,issue:"reading"};
            return {status:result.status,data};
        } catch (error) {
            return {status:0,issue:error?.name === "TimeoutError" ? "timeout" : stage};
        }
    }
    const result = await send();
    const streaming = path === "/api/beta/translate" && result.status === 200;
    const mime = streaming ? "application/x-ndjson" : "application/json";
    if (result.url !== target || result.redirected || result.headers.get("content-type")?.split(";")[0] !== mime)
        throw Error("response");
    const reader = result.body.getReader();
    const decoder = new TextDecoder("utf-8",{fatal:true});
    let length = 0, data = "", first = null;
    while (true) {
        const part = await reader.read();
        if (part.done) break;
        length += part.value.length;
        if (length > (streaming ? 4096 : 2048)) { await reader.cancel(); throw Error("limit"); }
        data += decoder.decode(part.value,{stream:true});
        if (streaming && !first && data.includes("\n")) {
            const boundary = data.indexOf("\n");
            first = JSON.parse(data.slice(0,boundary));
            data = data.slice(boundary+1);
            if (Object.keys(first).sort().join() !== "requestId,text" || first.requestId !== payload.requestId ||
                typeof first.text !== "string" || first.text.length > 512 || !/\p{Script=Han}/u.test(first.text) ||
                /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Script=Hiragana}\p{Script=Katakana}]/u.test(first.text))
                throw Error("preview");
            webkit.messageHandlers.translation.postMessage(first);
        }
    }
    data += decoder.decode();
    if (streaming) {
        if (!first || !/^[^\r\n]+\n$/.test(data)) throw Error("incomplete");
        const final = JSON.parse(data);
        if (Object.keys(final).sort().join() !== "reading,requestId,text" ||
            final.requestId !== first.requestId || final.text !== first.text ||
            (final.reading !== null && typeof final.reading !== "string")) throw Error("mismatch");
    }
    return {status:result.status, data};
    """#
}
#endif
