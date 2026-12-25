import SwiftUI

@MainActor
struct OwnerDeviceSetup: View {
    @Environment(\.scenePhase) private var phase
    @State private var fingerprint = ""
    @State private var status = ""
    @State private var operation: Task<Void, Never>?
    @State private var generation = UUID()
    private let store = KeychainGuestAttestKeyStore(scope: .firstEnrollmentProbe)

    var body: some View {
        Section("検証専用・端末の確認") {
            Text("音声認識と翻訳は端末内のみです。端末確認では録音・翻訳・解説の生成をしません。")
            if fingerprint.isEmpty {
                Button("このアプリのキー指紋を表示") { prepare() }
            } else {
                Text(fingerprint).font(.footnote.monospaced()).textSelection(.enabled)
                Text("初回はこの指紋を担当者へ伝えてください。本人用の確認枠が開いたら、端末の証明をAppleと検証先に送ります。")
                Button("同意して登録・再確認") { confirm() }
            }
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
        guard phase == .active, operation == nil, OriginalInputOptions.build == "43.5" else { return }
        let token = generation
        status = ""
        operation = Task {
            defer { if generation == token { operation = nil } }
            do {
                let offline = GuestCheckJSONAPI { _, _ in throw GuestDeviceCheckError.unsupported }
                let flow = GuestDeviceCheckFlow(provider: AppleGuestAttest(), keyStore: store, api: offline)
                let prepared = try await flow.prepare()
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
        guard phase == .active, operation == nil, !fingerprint.isEmpty else { return }
        guard OriginalInputOptions.build == "43.5", let config = GuestTabsConfiguration() else {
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
                let key = try await check.prepareWithoutAudio(allowEnrollment: true)
                guard generation == token, !Task.isCancelled else { return }
                guard try key.fingerprint() == expected else { throw GuestDeviceCheckError.invalidKey }
                status = "同じキーで端末を確認しました。音声や文章は送っていません。"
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
