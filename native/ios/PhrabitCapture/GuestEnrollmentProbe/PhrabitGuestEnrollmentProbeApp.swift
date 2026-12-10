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
    @State private var phase: GuestAttestKey.Phase?
    @State private var ready = false
    @State private var busy = false
    @State private var result = ""
    private let keyStore = KeychainGuestAttestKeyStore(scope: .firstEnrollmentProbe)
    private let origin = Bundle.main.object(forInfoDictionaryKey: "PhrabitGuestEnrollmentOrigin") as? String ?? ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("ログインは不要です。この試験専用の端末キーを使います。既存のキーは変更しません。")
                    Text("Appleと検証先に端末確認データだけを送ります。録音・翻訳・計測値の送信は行いません。")
                }
                Section("端末確認") {
                    SecureField("本人用の検証コード", text: $ticket)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(busy)
                    Text(phase == .registered ? "この試験用のキーで登録済み" :
                         phase == .awaitingConfirmation ? "登録結果が未確認です。同じキーで再確認します。" : "この試験では未登録")
                    Button(phase == .registered || phase == .awaitingConfirmation ? "同じキーで再確認" : "初回登録を試す") {
                        guard !busy, ready, let endpoint else { return }
                        busy = true
                        result = "検証中…"
                        Task { await run(endpoint) }
                    }
                    .disabled(!ready || busy || endpoint == nil)
                    if !result.isEmpty {
                        Text(result)
                    }
                }
                if origin.isEmpty {
                    Text("このビルドには検証先が設定されていません。")
                }
            }
            .navigationTitle("ゲストの初回登録")
        }
        .onAppear { readStoredPhase() }
    }

    private var endpoint: GuestEnrollmentEndpoint? {
        GuestEnrollmentEndpoint(origin: origin, ticket: ticket.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private func readStoredPhase() {
        do {
            phase = try keyStore.read()?.phase
            ready = true
        } catch {
            ready = false
            result = "試験用キーの保存先を読み取れませんでした。キーは変更していません。"
        }
    }

    private func run(_ endpoint: GuestEnrollmentEndpoint) async {
        defer {
            busy = false
            readStoredPhase()
        }
        let transport = GuestEnrollmentTransport()
        let api = GuestCheckJSONAPI { route, body in
            try await transport.exchange(endpoint.request(for: route, body: body))
        }
        let flow = GuestDeviceCheckFlow(provider: AppleGuestAttest(), keyStore: keyStore, api: api)
        do {
            switch try keyStore.read()?.phase {
            case .registered, .awaitingConfirmation:
                try await flow.confirm()
                result = "同じ試験用キーで再確認できました。"
            case .allocated, nil:
                _ = try await flow.prepare()
                try await flow.enroll()
                result = "ログインなしで初回登録できました。"
            }
        } catch GuestDeviceCheckError.unsupported {
            result = "この端末ではAppleの端末確認を利用できません。"
        } catch {
            result = "確認できませんでした。検証コード・期限・通信を確認してください。キーは作り直しません。"
        }
    }
}
