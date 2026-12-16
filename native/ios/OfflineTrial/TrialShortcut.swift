import AppIntents
import Foundation

struct TrialVoiceIntent: AppIntent {
    static var title: LocalizedStringResource = "端末で話して翻訳"
    static var description = IntentDescription("翻訳画面を開きます。事前に許可した場合だけマイクが起動します。")
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        TrialLaunch.enqueue()
        return .result()
    }
}

struct TrialShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TrialVoiceIntent(), phrases: ["\(.applicationName)で端末内翻訳"],
                    shortTitle: "端末で話して翻訳", systemImageName: "mic")
    }
}
