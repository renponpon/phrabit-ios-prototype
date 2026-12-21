#if PHRABIT_DAILY_BETA && !PHRABIT_INTEGRATION_PREVIEW
import Foundation

enum DailyInput {
    static func accepts(_ text: String) -> Bool {
        let options: String.CompareOptions = .regularExpression
        guard (1...48).contains(text.utf16.count), text == text.trimmingCharacters(in: .whitespacesAndNewlines),
              text.utf8.elementsEqual(text.precomposedStringWithCanonicalMapping.utf8),
              text.range(of: #"[\p{sc=Hiragana}\p{sc=Katakana}\p{sc=Han}]"#, options: options) != nil,
              text.range(of: #"[^\p{sc=Hiragana}\p{sc=Katakana}\p{sc=Han}ー々0-9０-９ 　、。？！?!・「」『』（）,.]"#, options: options) == nil else { return false }
        let compact = text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: #"[ 　、。・,.]"#, with: "", options: options)
        return compact.range(of: #"\d{5}|パスワード|暗証番号|認証コード|クレジットカード|電話番号|メールアドレス|マイナンバー"#, options: options) == nil
    }
}

@MainActor
protocol DailyTransport: AnyObject {
    func prepareDevice()
    func translate(_ text: String) async throws -> TrialTextResult
    func invalidate()
    func close()
}

enum DailyPreparationIssue: String, Error {
    case closed = "試験時間・利用上限、または端末の確認状況をご確認ください。"
    case connection = "オンライン接続を解除し、設定から接続し直してください。"
    case failed = "端末認証の準備ができませんでした。通信状態をご確認ください。"
}

#if os(iOS)
import SwiftUI
import WebKit

@MainActor
final class DailyConnection: DailyTransport {
    private let browser: PilotBrowser
    private let networkAvailable: () -> Bool
    private var enabled = true
    private var warming: Task<PilotTicket, Error>?
    private var started = ContinuousClock.now
    private lazy var connection = TrialDeviceConnection(browser: browser) { [weak self] in
        let allowed = self?.enabled == true
        return TrialTextAccess(textConsent: allowed, deviceVerified: false, regionAllowed: allowed,
                               ageAllowed: allowed, connected: self?.connected == true)
    }

    init(browser: PilotBrowser, networkAvailable: @escaping () -> Bool) {
        self.browser = browser
        self.networkAvailable = networkAvailable
    }

    private var connected: Bool {
        #if PHRABIT_INTEGRATED_STUDY
        let buildAllowed = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String == "24.1"
        #else
        let buildAllowed = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String == "22.1"
        #endif
        return buildAllowed && enabled && networkAvailable() && browser.ready && browser.page != nil &&
            browser.web.url == browser.page && !browser.web.isLoading && UIApplication.shared.applicationState == .active
    }

    func prepareDevice() {
        guard connected, warming == nil else { return }
        started = ContinuousClock.now
        warming = Task { [connection] in
            try Task.checkCancellation()
            return try await connection.confirmPreparedDevice()
        }
    }

    func translate(_ text: String) async throws -> TrialTextResult {
        try await perform(text) { service, request in try await service.translate(request) }
    }

    #if PHRABIT_INTEGRATED_STUDY
    func lesson(_ text: String, target: String) async throws -> [String:String] {
        try await perform(text) { service, request in try await service.lesson(request, target: target) }
    }
    #endif

    private var submitting = false
    private func perform<Value>(_ text: String,
                                send: @MainActor (TrialVerifiedTextService, TrialTextRequest) async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard connected, !submitting, DailyInput.accepts(text) else { throw DailyPreparationIssue.connection }
        submitting = true
        defer { submitting = false }
        if ContinuousClock.now >= started.advanced(by: .seconds(20)) { invalidate() }
        prepareDevice()
        guard let pending = warming else { throw DailyPreparationIssue.failed }
        let began = started
        defer { if started == began { invalidate() } }
        let service: TrialVerifiedTextService
        let request: TrialTextRequest
        do {
            let ticket = try await pending.value
            try Task.checkCancellation()
            guard connected, started == began else { throw DailyPreparationIssue.connection }
            service = try connection.service()
            request = try service.prepare(ticket, started: began, text: text)
        } catch PilotBrowser.Failure.closed {
            throw DailyPreparationIssue.closed
        } catch PilotBrowser.Failure.login {
            throw DailyPreparationIssue.connection
        } catch {
            try Task.checkCancellation()
            throw DailyPreparationIssue.failed
        }
        return try await send(service, request)
    }

    func invalidate() {
        warming?.cancel()
        warming = nil
        connection.invalidate()
    }

    func close() {
        enabled = false
        invalidate()
        browser.close()
    }
}

private struct DailyPage: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor
struct DailyConnectionView: View {
    @ObservedObject var model: TrialSession
    @StateObject private var browser = PilotBrowser()
    @Environment(\.dismiss) private var dismiss
    @State private var consent = false
    @State private var attached = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !consent {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("日本国内・18歳以上のご本人限定").font(.headline)
                        Text("日本語から中国語（簡体）へ。最長14.8秒、48文字まで。音声認識は端末内で行います。")
                        Text("接続にはVercelログインが必要です。録音中に端末認証を準備します。音声、途中の認識文、保存履歴は送りません。")
                        Text("「Terraで翻訳（OpenAIに送信）」を押すと、表示中の日本語をPhrabitの検証サーバー経由でOpenAIへ送ります。個人情報や機密情報を含めないでください。端末内で答えられる定型文は送りません。")
                        Text("接続中の標準はTerraです。オフラインでは準備済みの端末内翻訳を使います。通信が戻っても自動送信しません。")
                        Text("同意はアプリ終了まで。設定からいつでも接続を解除できます。")
                        Button("条件を満たし、同意して接続する") {
                            consent = true
                            browser.open()
                        }.buttonStyle(.borderedProminent)
                    }
                }
            } else if browser.ready {
                Text("本人用の検証先に接続しました。入力内容はまだ送っていません。")
                Button("翻訳画面で使う") {
                    let session = model
                    guard session.dailyPathAvailable else { return }
                    attached = session.attachDaily(DailyConnection(browser: browser) { [weak session] in
                        session?.dailyPathAvailable == true
                    })
                    if attached { model.presented = nil }
                }.buttonStyle(.borderedProminent).disabled(!model.idle || model.offline)
            } else {
                Text(browser.message).font(.footnote)
                DailyPage(web: browser.web)
                Button("接続し直す") { browser.open() }
            }
        }
        .padding().navigationTitle("Terraに接続")
        .toolbar { Button("戻る") { dismiss() } }
        .onDisappear { if !attached { browser.close() } }
    }
}
#endif
#endif

#if os(iOS) && (PHRABIT_DAILY_BETA || PHRABIT_INTEGRATION_PREVIEW)
import SwiftUI

@main
struct DailyBetaApp: App {
    var body: some Scene {
        #if PHRABIT_INTEGRATION_PREVIEW
        WindowGroup { IntegratedPreviewScreen().preferredColorScheme(.dark) }
        #elseif PHRABIT_INTEGRATED_STUDY
        WindowGroup { StudyScreen().preferredColorScheme(.dark) }
        #else
        WindowGroup { TrialScreen().preferredColorScheme(.dark) }
        #endif
    }
}
#endif
