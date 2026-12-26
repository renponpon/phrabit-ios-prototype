import SwiftUI

@MainActor
struct OwnerDeviceSetup: View {
    let useTerra: (GuestAttestKey) -> Void
    let disableTerra: () -> Void
    @State private var accepting = false
    @Environment(\.scenePhase) private var phase
    @State private var fingerprint = ""
    @State private var status = ""
    @State private var operation: Task<Void, Never>?
    @State private var generation = UUID()
    private let store = KeychainGuestAttestKeyStore(scope: .firstEnrollmentProbe)

    var body: some View {
        Section("検証専用・端末の確認") {
            Text("本人限定・日本国内の18歳以上。登録済み端末の証明をAppleと検証先に送ります。音声認識は端末内で、音声は送りません。")
            if fingerprint.isEmpty {
                Button("このアプリのキー指紋を表示") { prepare() }
            } else {
                Text(fingerprint).font(.footnote.monospaced()).textSelection(.enabled)
                Text("Terraでは「送信」を押したときだけ日本語をOpenAIに送ります。解説はログインメニューで別に同意した場合だけ、翻訳後に原文・訳文・読みをGeminiに送ります。")
                Toggle("条件を満たし、文章の送信に同意する", isOn: $accepting)
                Button("登録済みの端末を確認してTerraを使う") { confirm() }.disabled(!accepting)
            }
            Button("端末内だけで使う") { disableTerra(); accepting = false; status = "Terraを切断しました。" }
            if operation != nil { ProgressView() }
            if !status.isEmpty { Text(status) }
        }
        .disabled(operation != nil || phase != .active)
        .onChange(of: phase) { _, next in
            if next != .active { stop() }
        }
        .onDisappear { stop() }
    }

    private func stop() {
        generation = UUID()
        operation?.cancel()
        operation = nil
        fingerprint = ""
        status = ""
    }

    private func prepare() {
        guard phase == .active, operation == nil, OriginalInputOptions.build == "43.6" else { return }
        let token = generation
        status = ""
        operation = Task {
            defer { if generation == token { operation = nil } }
            do {
                guard let key = try store.read(), key.phase == .registered else { throw GuestDeviceCheckError.invalidKey }
                try Task.checkCancellation()
                let prepared = try key.fingerprint()
                guard generation == token, !Task.isCancelled else { return }
                fingerprint = prepared
            } catch {
                if generation == token { status = "キーを準備できません（D0-01）。アプリを削除せず、担当者にお知らせください。" }
            }
        }
    }

    private func reportFailure(_ code: String) {
        status = "端末確認が完了していません（\(code)）。自動で再送しません。再操作やアプリの削除はせず、この番号をお知らせください。"
    }

    private func confirm() {
        guard phase == .active, operation == nil, accepting, !fingerprint.isEmpty else { return }
        guard OriginalInputOptions.build == "43.6", let config = GuestTabsConfiguration() else {
            reportFailure("D0-02")
            return
        }
        let token = generation
        let expected = fingerprint
        status = ""
        operation = Task {
            defer { if generation == token { operation = nil } }
            do {
                let check = GuestBetaTranslation(provider: AppleGuestAttest(), store: store, consent: {
                    generation == token && !Task.isCancelled && phase == .active &&
                        (try? store.read()?.fingerprint()) == expected
                }, exchange: config.exchange)
                let key = try await check.prepareWithoutAudio(allowEnrollment: false)
                guard generation == token, !Task.isCancelled else { return }
                guard try key.fingerprint() == expected else { throw GuestDeviceCheckError.invalidKey }
                useTerra(key)
                status = "登録済み端末を確認しました。閉じて「Terra」の表示をご確認ください。"
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                switch error {
                case let failure as OwnerDeviceRoute.Failure: reportFailure(failure.code)
                case GuestDeviceCheckError.invalidKey, GuestDeviceCheckError.unsupportedKeyState,
                     GuestDeviceCheckError.storageUnavailable: reportFailure("D0-03")
                case GuestDeviceCheckError.invalidChallenge: reportFailure("D0-04")
                case GuestDeviceCheckError.invalidProof: reportFailure("D0-05")
                case GuestDeviceCheckError.unexpectedResponse, is DecodingError: reportFailure("D0-06")
                case is CancellationError: reportFailure("D0-07")
                default: reportFailure("D0-08")
                }
            }
        }
    }
}
