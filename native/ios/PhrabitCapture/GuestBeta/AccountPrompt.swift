#if PHRABIT_ACCOUNT_PILOT
import AuthenticationServices
import SwiftUI

struct AccountPrompt: Identifiable {
    let id = UUID()
    let page: UUID
    let nonce: String
    let purpose: String
    let reply: (Any?, String?) -> Void
}

struct AccountPromptView: View {
    let prompt: AccountPrompt
    let choose: (UUID, [String: String]) -> Void
    @State private var authorizing = false

    var body: some View {
        let login = prompt.purpose == "login"
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                #if PHRABIT_ISOLATED_ACCOUNT
                Text(login ? "テスト用のAppleログイン" : "テストアカウントの確認").font(.title2.bold())
                Text(login ? "検証専用のアプリです。既存のPhrabitとは別のアカウントを作ります。"
                     : "テスト用のアカウントと同じApple Accountで確認してください。この操作だけでは退会しません。")
                #else
                Text(login ? "ログインは任意です" : "削除するアカウントの確認").font(.title2.bold())
                Text(login
                     ? "ログインすると保存と学習記録を同期できます。以前の記録を見るには、前と同じ方法でログインしてください。ゲストの記録は別に残ります。"
                     : "ログイン中と同じアカウントを選んでください。本人確認だけでは削除されません。")
                if login {
                    Text("Appleでメールを非公開にすると、以前のGoogleアカウントとは別の記録になることがあります。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                #endif
                SignInWithAppleButton(.signIn) { request in
                    authorizing = true
                    request.requestedScopes = login ? [.email] : []
                    request.nonce = prompt.nonce
                    request.state = prompt.id.uuidString
                } onCompletion: { result in
                    authorizing = false
                    guard case .success(let authorization) = result else {
                        if case .failure(let error) = result,
                           (error as? ASAuthorizationError)?.code == .canceled { return }
                        choose(prompt.id, ["failure": "apple"])
                        return
                    }
                    guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                          credential.state == prompt.id.uuidString,
                          let data = credential.identityToken, (1...16384).contains(data.count),
                          let token = String(data: data, encoding: .utf8) else {
                        choose(prompt.id, ["failure": "credential"])
                        return
                    }
                    var response = ["provider": "apple", "token": token]
                    if !login, let code = credential.authorizationCode, (1...2048).contains(code.count),
                       let value = String(data: code, encoding: .utf8) {
                        response["authorizationCode"] = value
                    }
                    choose(prompt.id, response)
                }
                .signInWithAppleButtonStyle(.white)
                .frame(height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                #if !PHRABIT_ISOLATED_ACCOUNT
                if login || prompt.purpose == "linked" {
                    Button {
                        choose(prompt.id, ["provider": "google"])
                    } label: {
                        Text("Googleでログイン").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                            .foregroundStyle(.black).background(.white, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                #endif
                Button(login ? "ログインせずに使う" : "キャンセル") {
                    choose(prompt.id, ["failure": "cancelled"])
                }.frame(maxWidth: .infinity, minHeight: 44)
                #if !PHRABIT_ISOLATED_ACCOUNT
                if login {
                    Button("音声送信の同意を取り消す") {
                        choose(prompt.id, ["provider": "revoke"])
                    }.frame(maxWidth: .infinity, minHeight: 44)
                }
                #endif
            }
            .disabled(authorizing)
            .padding(24)
        }
        .presentationDetents([.fraction(0.72), .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(authorizing)
        .preferredColorScheme(.dark)
    }
}
#endif
