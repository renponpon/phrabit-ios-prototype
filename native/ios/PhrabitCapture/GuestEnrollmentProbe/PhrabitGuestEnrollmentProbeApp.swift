import SwiftUI

@main
struct PhrabitGuestEnrollmentProbeApp: App {
    var body: some Scene {
        WindowGroup {
            GuestEnrollmentProbeView()
        }
    }
}

@MainActor
private struct GuestEnrollmentProbeView: View {
    @State private var ticket = ""
    @State private var ready = false
    @State private var busy = false
    @State private var result = ""
    private let keyStore = KeychainGuestAttestKeyStore(scope: .firstEnrollmentProbe)
    private let origin = Bundle.main.object(forInfoDictionaryKey: "PhrabitGuestEnrollmentOrigin") as? String ?? ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("29.1で登録した試験用キーを再確認します。ログインや初回登録のやり直しは不要です。")
                    Text("検証先に端末確認データだけを送ります。録音・翻訳・計測値の送信は行いません。")
                }
                Section("端末確認") {
                    SecureField("本人用の検証コード", text: $ticket)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(busy)
                    Text(ready ? "登録済みの試験用キーを使います。" : "登録済みの試験用キーがありません。キーは作り直しません。")
                    Button("同じキーで再確認") {
                        guard !busy, ready, let endpoint else { return }
                        busy = true
                        result = "検証中…"
                        Task { await run(endpoint) }
                    }
                    .disabled(!ready || busy || endpoint == nil)
                }
                Section("エラー表示（模擬・通信なし）") {
                    Button("期限切れ表示を試す") { showSimulation(.expired) }
                        .disabled(busy)
                    Button("通信エラー表示を試す") { showSimulation(.offline) }
                        .disabled(busy)
                }
                if !result.isEmpty {
                    Section("結果") {
                        Text(result)
                    }
                }
                if origin.isEmpty {
                    Text("このビルドには検証先が設定されていません。")
                }
            }
            .navigationTitle("ゲスト端末の再確認")
        }
        .onAppear { readStoredPhase() }
    }

    private var endpoint: GuestEnrollmentEndpoint? {
        GuestEnrollmentEndpoint(origin: origin, ticket: ticket.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private func readStoredPhase() {
        do {
            ready = try keyStore.read()?.phase == .registered
        } catch {
            ready = false
            result = "試験用キーの保存先を読み取れませんでした。キーは変更していません。"
        }
    }

    private func showSimulation(_ failure: GuestEnrollmentCheckFailure) {
        result = "模擬表示：\n" + failure.message
    }

    private func run(_ endpoint: GuestEnrollmentEndpoint) async {
        defer {
            busy = false
            readStoredPhase()
        }
        let transport = GuestEnrollmentTransport()
        let api = GuestCheckJSONAPI { route, body in
            let request = try endpoint.request(for: route, body: body)
            return try GuestEnrollmentCheckFailure.checked(try await transport.exchange(request))
        }
        let flow = GuestDeviceCheckFlow(provider: AppleGuestAttest(), keyStore: RegisteredEnrollmentKey(store: keyStore), api: api)
        do {
            try await flow.confirm()
            result = "同じ試験用キーで再確認できました。"
        } catch GuestDeviceCheckError.unsupported {
            result = "この端末ではAppleの端末確認を利用できません。"
        } catch {
            result = GuestEnrollmentCheckFailure.from(error).message
        }
    }
}

@MainActor
private struct RegisteredEnrollmentKey: GuestAttestKeyStore {
    let store: KeychainGuestAttestKeyStore

    func read() throws -> GuestAttestKey? {
        guard let key = try store.read(), key.phase == .registered else { return nil }
        return key
    }

    func insert(_ key: GuestAttestKey) throws {
        throw GuestDeviceCheckError.storageUnavailable
    }

    func replace(_ old: GuestAttestKey, with new: GuestAttestKey) throws {
        throw GuestDeviceCheckError.storageUnavailable
    }
}
