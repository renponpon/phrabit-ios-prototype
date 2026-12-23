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
        let buildAllowed = OriginalInputOptions.permittedBuild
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
