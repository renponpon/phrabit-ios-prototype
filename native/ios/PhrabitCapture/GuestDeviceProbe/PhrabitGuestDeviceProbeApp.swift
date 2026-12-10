import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
@MainActor
struct PhrabitGuestDeviceProbeApp: App {
    var body: some Scene {
        WindowGroup { GuestDeviceProbeView() }
    }
}

@MainActor
private struct GuestDeviceProbeView: View {
    @Environment(\.openURL) private var openURL
    @StateObject private var exchange = GuestProbeBrowserExchange()
    @FocusState private var editingAddress: Bool
    @State private var address = ""
    @State private var hasRegisteredKey = false
    @State private var keyNotice = ""
    @State private var status: String?
    @State private var pasteNotice: String?
    @State private var running: Task<Void, Never>?
    private let keyStore = KeychainGuestAttestKeyStore()

    private var previewURL: URL? {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"\Ahttps://phrabit-ios-guest-preview-[a-z0-9]{9,16}-renponpons-projects\.vercel\.app/api/ios/guest/device-test\z"#
        guard value.utf8.count <= 140, value.range(of: pattern, options: .regularExpression) != nil,
              let url = URL(string: value), url.absoluteString == value else { return nil }
        return url
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("本人用の端末確認です。録音・翻訳・音声送信は行いません。")
                    Text(keyNotice).font(.footnote)
                }

                Section {
                    TextField("案内された検証ページURL", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .focused($editingAddress)
                        .disabled(running != nil)
                    Button("ブラウザで検証ページを開く") {
                        if let previewURL { openURL(previewURL) }
                    }
                    .disabled(previewURL == nil)
                    Button("同じキーで再確認", action: run)
                        .disabled(!hasRegisteredKey || previewURL == nil || running != nil)
                } header: { Text("同じキーで再確認") }

                if let step = exchange.step {
                    Section {
                        Text(step.phase.title)
                            .font(.headline)
                            .accessibilityIdentifier("deviceCheckStep")
                        if exchange.pending != nil {
                            Button(step.phase == .firstExchange ? "1回目の確認データをコピー" : "2回目の確認データをコピー") {
                                copyCurrentRequest(step)
                            }
                            Text("ブラウザの「アプリの確認データ」に貼って送信し、「結果をコピー」を押してから、ここでペーストしてください。")
                                .font(.footnote)
                            PasteButton(payloadType: String.self) { items in acceptResult(items.first) }
                                .accessibilityLabel("結果を貼り付け")
                            if let pasteNotice { Text(pasteNotice).foregroundStyle(.red) }
                        } else if step.phase == .preparingProof {
                            Text("操作は不要です。準備ができると、2回目のコピーボタンが表示されます。")
                                .font(.footnote)
                        }
                    } header: { Text("進行状況") }
                }

                if running != nil && status == nil {
                    Button("中止", role: .cancel) {
                        stop("中止しました。キーは作り直しません。")
                    }
                }
                if let status {
                    Text(status)
                        .accessibilityIdentifier("deviceCheckStatus")
                }
            }
            .navigationTitle("Phrabit 端末確認")
            .onAppear { refreshSavedState() }
            .task(id: exchange.step) { [step = exchange.step] in
                guard let step else { return }
                do {
                    try await Task.sleep(for: .seconds(max(0, step.deadline.timeIntervalSinceNow)))
                    guard exchange.step == step else { return }
                    stopForTimeout(step)
                } catch is CancellationError {
                    return
                } catch {
                    return
                }
            }
        }
    }

    private func refreshSavedState() {
        do {
            hasRegisteredKey = try keyStore.read()?.phase == .registered
            keyNotice = hasRegisteredKey ? "登録済みの端末キーを使います。" : "登録済みのキーが見つかりません。作り直さず、担当者にお知らせください。"
        } catch {
            hasRegisteredKey = false
            keyNotice = "保存した端末キーを読み取れませんでした。作り直さず、担当者にお知らせください。"
        }
    }

    private func copyCurrentRequest(_ step: GuestProbeBrowserExchange.Step) {
        guard let text = exchange.copyableRequest() else {
            if step.deadline <= Date() { stopForTimeout(step) }
            return
        }
        UIPasteboard.general.setItems([[UTType.plainText.identifier: text]], options: [
            .localOnly: true, .expirationDate: step.deadline
        ])
    }

    private func acceptResult(_ value: String?) {
        guard let step = exchange.step else { return }
        switch value.map(exchange.accept) ?? .wrongResult {
        case .accepted:
            pasteNotice = nil
        case .wrongResult:
            pasteNotice = "この回の結果ではありません。ブラウザで最新の「結果をコピー」を押してください。"
        case .expired:
            stopForTimeout(step)
        }
    }

    private func stopForTimeout(_ step: GuestProbeBrowserExchange.Step) {
        stop("確認を停止しました。\(step.phase.timeoutMessage) キーは作り直さず、この表示を担当者にお知らせください。")
    }

    private func stop(_ message: String) {
        status = message
        pasteNotice = nil
        running?.cancel()
        exchange.cancel()
    }

    private func run() {
        guard hasRegisteredKey, previewURL != nil, running == nil else { return }
        editingAddress = false
        status = nil
        pasteNotice = nil
        let api = GuestCheckJSONAPI(exchange: exchange.send)
        let flow = GuestDeviceCheckFlow(provider: AppleGuestAttest(), keyStore: keyStore, api: api)
        running = Task { @MainActor in
            defer {
                exchange.cancel()
                running = nil
            }
            do {
                try await flow.confirm()
                try Task.checkCancellation()
                status = "同じキーで再確認できました。"
            } catch is CancellationError {
                if status == nil { status = "中止しました。キーは作り直しません。" }
            } catch {
                guard !Task.isCancelled else { return }
                status = "確認を停止しました。\(failureReason(error)) キーは作り直さず、この表示を担当者にお知らせください。"
            }
        }
    }

    private func failureReason(_ error: Error) -> String {
        if let failure = error as? GuestProbeBrowserExchange.Failure { return failure.message }
        switch error as? GuestDeviceCheckError {
        case .unsupported: return "この端末ではApp Attestを利用できません。"
        case .invalidKey, .unsupportedKeyState, .storageUnavailable: return "保存した端末キーを読み取れませんでした。"
        case .invalidChallenge: return "1回目の確認データが無効か、期限が切れています。"
        case .invalidProof: return "端末が作った2回目の確認データの形式が正しくありません。"
        default:
            if error is DecodingError || exchange.step?.phase == .checkingResult {
                return "ブラウザから受け取った結果の形式を確認できませんでした。"
            }
            if exchange.step?.phase == .preparingProof { return "端末が2回目の確認データを作成できませんでした。" }
            return "端末確認を開始できませんでした。"
        }
    }
}
