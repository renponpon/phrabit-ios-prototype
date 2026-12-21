import AVFoundation
import SwiftUI
import Translation

extension Color {
    static let ink = Color(red: 21/255, green: 28/255, blue: 45/255)
    static let panel = Color(red: 38/255, green: 49/255, blue: 73/255)
    static let iris = Color(red: 143/255, green: 155/255, blue: 1)
    static let mist = Color(red: 216/255, green: 221/255, blue: 1)
}

struct TrialButton: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.bold())
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(primary ? Color.ink : Color.mist)
            .background(primary ? Color.iris : Color.ink.opacity(0.75), in: RoundedRectangle(cornerRadius: 14))
            .opacity(enabled ? configuration.isPressed ? 0.75 : 1 : 0.5)
    }
}

@MainActor
struct TrialScreen: View {
    @StateObject private var model = TrialSession()
    @Environment(\.scenePhase) private var scene
    @State private var obscured = false
    @AppStorage("OfflineTrial.didSetUp") private var didSetUp = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if !model.message.isEmpty && model.message != TrialIssue.persistence.rawValue {
                Text(model.message).font(.footnote).foregroundStyle(Color.mist)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 10)
                    .accessibilityAddTraits(.isStaticText)
            }
            if model.idle, model.tab == .home, model.needsSetup || (!didSetUp && model.answer == nil && model.input.isEmpty) {
                Button(model.needsSetup ? "準備状況を確認" : "はじめに：言語と音声を準備") { model.presented = .setup }
                    .buttonStyle(TrialButton()).padding(.horizontal, 20).padding(.bottom, 8)
            }
            switch model.tab {
            case .home: TrialHome(model: model)
            case .practice: TrialPractice(model: model)
            case .library: TrialLibrary(model: model)
            }
            tabs
        }
        .foregroundStyle(.white).tint(Color.iris)
        .background(Color.ink.ignoresSafeArea())
        .sheet(item: $model.presented) { panel in
            switch panel {
            case .setup: TrialSetup(model: model)
            case .examples: TrialExamples(model: model)
            }
        }
        .onChange(of: scene, initial: true) { _, state in
            obscured = state != .active
            model.scene(state)
        }
        .onReceive(NotificationCenter.default.publisher(for: TrialLaunch.notification)) { _ in model.handleShortcut() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               type == AVAudioSession.InterruptionType.began.rawValue,
               model.phase == .recording || model.phase == .starting {
                model.cancel("マイクが中断されたため録音を破棄しました。")
            }
        }
        .overlay { if obscured { Color.ink.ignoresSafeArea() } }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Phrabit").font(.title3.bold())
            Text("フレービット").font(.caption).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            Button { model.presented = .setup } label: {
                Text(model.connectionTitle).font(.footnote.bold()).padding(.horizontal, 14).padding(.vertical, 9)
                    .foregroundStyle(Color.mist).background(Color.panel, in: Capsule())
            }.disabled(!model.idle)
            Button { model.presented = .setup } label: {
                Image(systemName: "line.3.horizontal").font(.title3.bold())
                    .frame(width: 38, height: 44).foregroundStyle(Color.mist)
            }.disabled(!model.idle).accessibilityLabel("設定")
        }.padding(.leading, 16).padding(.trailing, 10).padding(.bottom, 6)
    }

    private var tabs: some View {
        HStack(spacing: 8) {
            ForEach(TrialTab.allCases, id: \.self) { tab in
                let selected = model.tab == tab
                Button { model.changeTab(tab) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.symbol).font(.system(size: 20, weight: .semibold)).frame(height: 24)
                        Text(tab.rawValue).font(.footnote.bold())
                    }
                    .foregroundStyle(selected ? Color.ink : Color.mist)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .background(selected ? Color.iris : Color.clear, in: RoundedRectangle(cornerRadius: 16))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(.horizontal, 16).padding(.top, 12)
    }
}

@MainActor
struct TrialLanguage: View {
    @ObservedObject var model: TrialSession
    var body: some View {
        Menu {
            ForEach(LabTarget.allCases, id: \.rawValue) { language in
                Button(language.title) { model.changeLanguage(language) }
            }
        } label: {
            HStack(spacing: 6) {
                Text(model.target.title)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .font(.body.bold()).foregroundStyle(Color.mist)
            .frame(maxWidth: .infinity, minHeight: 44)
        }.disabled(!model.idle).accessibilityLabel("翻訳先言語、" + model.target.title)
    }
}

@MainActor
private struct TrialSetup: View {
    @ObservedObject var model: TrialSession
    @AppStorage("OfflineTrial.allowQuickCapture") private var quickCapture = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                #if PHRABIT_DAILY_BETA
                Section("Terra ・ 中国語（簡体）") {
                    if model.connectedDaily {
                        Button("Terraを切断して端末内だけで使う", role: .destructive) { model.disconnectDaily() }
                        Text("「Terraで翻訳（OpenAIに送信）」を押すまで日本語は送りません。音声認識は端末内で行います。").font(.footnote)
                    } else {
                        NavigationLink("Terraに接続する") { DailyConnectionView(model: model) }.disabled(model.offline)
                        Text("接続後はTerraが標準です。オフラインでも使えるよう、下の言語データも準備してください。").font(.footnote)
                    }
                }.disabled(!model.idle)
                #endif
                if model.offersOnline {
                    Section {
                        Toggle("手入力のオンライン翻訳を許可", isOn: Binding(
                            get: { model.onlineEnabled }, set: { model.enableOnline($0) }
                        )).disabled(!model.idle)
                    } header: {
                        Text("本人用テスト・今回のみ")
                    } footer: {
                        Text("オンにして「送信して翻訳」を押すと、入力文と翻訳先をPhrabitの検証サーバー経由でOpenAIに送ります。個人情報は入力しないでください。録音とその認識文、保存履歴は送りません。画面を離れてバックグラウンドに入るとオフに戻ります。")
                    }
                }
                Section {
                    TrialLanguage(model: model)
                    Button(model.target.title + "と音声認識を準備") { model.prepareLanguage(withVoice: true) }
                        .fontWeight(.semibold)
                    Button("文字翻訳だけ準備") { model.prepareLanguage() }
                    Button("日本語の音声認識を準備") { model.prepareSpeech() }
                    Button("全言語と音声認識を一括準備") { model.prepareLanguage(all: true) }
                } header: {
                    Text("初回のみ・通信できる場所で")
                } footer: {
                    Text("最初は使う言語だけで十分です。準備だけでは録音しません。音声認識は端末内で行います。")
                }.disabled(!model.idle)
                if !model.idle {
                    ProgressView(model.message.isEmpty ? model.phase.rawValue : model.message)
                    Button("中止", role: .cancel) { model.cancel() }
                } else if !model.message.isEmpty {
                    Text(model.message)
                }
                Section("ロック画面から使う") {
                    Toggle("ショートカットで録音を開始", isOn: $quickCapture)
                    Text("① 翻訳画面で「音声」を押してマイクを許可し、キャンセルします。\n② ロック画面を長押しして「カスタマイズ」から「ショートカット」を追加します。\n③ 「端末で話して翻訳」を選びます。上の設定がオンなら認証後に録音が始まります。通常起動では録音しません。").font(.footnote)
                }
                #if PHRABIT_DAILY_BETA
                if model.shortcutWait != nil || model.manualWait != nil {
                    Section {
                        if let wait = model.shortcutWait { startWait("ショートカット（認証後）", wait) }
                        if let wait = model.manualWait { startWait("アプリ内の音声ボタン", wait) }
                    } header: {
                        Text("録音開始まで・各経路の直近の成功分")
                    } footer: {
                        Text("ショートカットは認証後の要求受付から、アプリ内は音声ボタンを押してから、録音中の状態になるまでを計測します。ロック画面で押してから認証・受け取りまでの時間は含みません。初回のマイク許可待ちは権限確認に含まれます。数値は端末内のメモリだけに保持します。")
                    }
                }
                #endif
                Section("Phrabit β") {
                    Text("中国語の読みは普通話です。訳と読みは候補なので、大切な内容は相手にも確認してください。")
                    #if PHRABIT_DAILY_BETA
                    Text("オフライン、Terra未接続、英語・中国語（繁体）は端末内で翻訳します。例文は用意済みの教材です。")
                    #else
                    Text("通常は端末内で翻訳します。例文はあらかじめ用意した教材です。")
                    #endif
                    Text("追加したカードと練習記録はこの端末だけに保存されます。普段のPhrabitとの同期やバックアップはありません。")
                }.font(.footnote)
            }
            .navigationTitle("言語と音声").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("閉じる") { dismiss() } }
            .translationTask(model.preparation) { session in await model.download(session) }
            .onDisappear { if !model.idle { model.cancel() } }
        }
    }

    #if PHRABIT_DAILY_BETA
    private func startWait(_ title: String, _ wait: TrialStartWait) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(title)　\(wait.totalMs) ms").font(.subheadline.bold())
            if let handoff = wait.handoffMs { Text("前面での処理開始まで \(handoff) ms") }
            Text("音声準備の呼び出しまで \(wait.dispatchMs) ms")
            Text("認識データ・権限確認 \(wait.checksMs) ms")
            Text("マイク起動 \(wait.captureMs) ms")
        }.font(.footnote.monospacedDigit())
    }
    #endif
}

@MainActor
private struct TrialExamples: View {
    @ObservedObject var model: TrialSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.examples(), id: \.source) { example in
                        Button { model.selectExample(example) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(example.source).foregroundStyle(.white)
                                Text(example.text).font(.subheadline).foregroundStyle(Color.mist)
                            }.multilineTextAlignment(.leading).padding(.vertical, 6)
                        }
                    }
                } header: {
                    Text("タップして訳と使い方を表示")
                } footer: {
                    Text("通信や言語の準備は不要です。選んだ例文で入力欄を置き換えます。")
                }
            }
            .navigationTitle(model.target.title + "の例文").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("閉じる") { dismiss() } }
        }
    }
}

@MainActor
private struct TrialHome: View {
    @ObservedObject var model: TrialSession
    @FocusState private var editing: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    editor.id("editor")
                    #if PHRABIT_DAILY_BETA
                    if model.idle, model.target == .zh, !model.connectedDaily, !model.offline, model.answer == nil {
                        Button { editing = false; model.presented = .setup } label: {
                            Label("Terraを設定する", systemImage: "cloud")
                                .font(.subheadline.bold()).frame(minHeight: 44)
                        }
                    }
                    #endif
                    if let retry = model.retryText {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("今回聞き取った日本語").font(.caption).foregroundStyle(Color.mist)
                            Text(retry).textSelection(.enabled)
                            Button("入力欄をこの文に置き換える") { model.recoverText() }.buttonStyle(TrialButton())
                        }.padding().background(Color.panel, in: RoundedRectangle(cornerRadius: 18))
                    }
                    if let answer = model.answer, model.idle, model.retryText == nil {
                        if !model.message.isEmpty && !model.deckNeedsReload &&
                            ![TrialIssue.limit.rawValue, TrialIssue.space.rawValue].contains(model.message) {
                            Text("前の翻訳").font(.footnote).foregroundStyle(Color.mist)
                        }
                        TrialResult(model: model, answer: answer) {
                            proxy.scrollTo("editor", anchor: .top)
                            editing = true
                        }.id("result")
                    }
                }.padding(.horizontal, 20).padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.phase) { _, phase in
                if phase != .idle { editing = false }
                if phase == .idle && model.answer != nil && model.message.isEmpty { proxy.scrollTo("result", anchor: .top) }
            }
            .onChange(of: model.answer?.source) { _, source in
                if source != nil && model.idle { proxy.scrollTo("result", anchor: .top) }
            }
            #if PHRABIT_DAILY_BETA
            .onChange(of: model.recognitionSuggestion) { _, suggestion in
                if suggestion != nil { proxy.scrollTo("review", anchor: .center) }
            }
            #endif
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("日本語").font(.body.bold()).foregroundStyle(Color.ink)
                    .frame(maxWidth: .infinity, minHeight: 40).background(Color.iris, in: RoundedRectangle(cornerRadius: 12))
                Image(systemName: "arrow.right").foregroundStyle(Color.mist)
                TrialLanguage(model: model)
            }.padding(.horizontal, 16).padding(.vertical, 10).background(Color.ink.opacity(0.65))
            VStack(spacing: 10) {
                HStack {
                    Text("日本語").font(.body.bold())
                    Spacer()
                    Button("消去") { model.edit("") }.disabled(!model.idle || model.input.isEmpty).font(.subheadline)
                }
                TextField("日本語を入力", text: Binding(get: { model.input }, set: { model.edit($0) }), axis: .vertical)
                    .focused($editing).disabled(!model.idle).font(.title2).lineLimit(3...7)
                    .autocorrectionDisabled().frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
                    .accessibilityLabel("翻訳する日本語")
                if let start = model.recordingStart {
                    TimelineView(.periodic(from: start, by: 0.1)) { clock in
                        let seconds = min(14.8, max(0, clock.date.timeIntervalSince(start)))
                        HStack {
                            Label("録音中", systemImage: "waveform").foregroundStyle(.pink)
                            Spacer()
                            Text("\(seconds, specifier: "%.1f") / 14.8 秒").monospacedDigit()
                        }.font(.footnote.bold())
                        ProgressView(value: seconds, total: 14.8)
                    }
                } else if !model.idle {
                    ProgressView(model.onlineInFlight ? "オンラインで翻訳中…" : model.phase.rawValue).font(.footnote)
                } else if model.onlineEnabled && model.localInputOnly {
                    Text("この文は端末内で翻訳します。新しく入力するときは「消去」を押してください。").font(.footnote)
                }
            }.padding(20)
            #if PHRABIT_DAILY_BETA
            if model.idle { review.id("review") }
            #endif
            HStack(spacing: 0) {
                if model.idle {
                    action("例文", "text.bubble") { editing = false; model.presented = .examples }
                    #if PHRABIT_DAILY_BETA
                    deviceAction
                    #else
                    action(model.manualOnline ? "送信して翻訳" : "翻訳", "paperplane") { editing = false; model.submit() }
                        .disabled(model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    #endif
                    action("音声", "mic") { editing = false; model.beginVoice() }
                } else {
                    action("キャンセル", "xmark") { model.cancel() }
                    if model.phase == .recording {
                        #if PHRABIT_DAILY_BETA
                        action(model.usesDaily ? "停止して確認" : "停止して翻訳", "stop.fill") { model.finishVoice() }
                            .background(Color.iris.opacity(0.22))
                        #else
                        action("停止して翻訳", "stop.fill") { model.finishVoice() }
                            .background(Color.iris.opacity(0.22))
                        #endif
                    }
                }
            }.background(Color.ink.opacity(0.28))
            #if PHRABIT_DAILY_BETA
            if model.idle, model.connectedDaily, model.target == .zh, !model.alreadySent,
               !model.dailySource.isEmpty, model.recognitionSuggestion == nil, model.resultRoute != "端末内・未送信" {
                terraAction
            }
            #endif
        }.background(Color.panel.opacity(0.8)).clipShape(RoundedRectangle(cornerRadius: 28))
    }

    #if PHRABIT_DAILY_BETA
    private var terraAction: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.offline ? "オフラインです。端末内翻訳を使えます。" :
                    (model.dailyRestriction ?? "表示中の日本語だけをOpenAIに送ります。個人情報は含めないでください。"))
                .font(.footnote).foregroundStyle(Color.mist)
            Button {
                editing = false
                model.sendDaily()
            } label: {
                Label("Terraで翻訳（OpenAIに送信）", systemImage: "paperplane.fill")
            }.buttonStyle(TrialButton(primary: true)).disabled(!model.usesDaily || model.dailyRestriction != nil)
        }.padding(16)
    }

    @ViewBuilder private var deviceAction: some View {
        if model.canRestoreTerra {
            action("Terraに戻る", "arrow.uturn.backward") { editing = false; model.restoreTerra() }
                .accessibilityHint("再送せず前の訳を表示します")
        } else {
            action(model.resultRoute == "Terra" ? "端末内で比較" : "端末内翻訳", "iphone") {
                editing = false
                model.submit()
            }.disabled(model.dailySource.isEmpty || model.recognitionSuggestion != nil)
        }
    }

    @ViewBuilder private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let suggestion = model.recognitionSuggestion {
                Text("こう言いましたか？").font(.subheadline.bold())
                Text(suggestion).font(.body)
                HStack {
                    Button("原文のまま") { model.resolveRecognition(useSuggestion: false) }
                        .buttonStyle(TrialButton())
                    Button("候補を使う") { model.resolveRecognition(useSuggestion: true) }
                        .buttonStyle(TrialButton(primary: true))
                }
                Text("選んだだけでは送信しません。").font(.footnote).foregroundStyle(Color.mist)
            }
            if !model.recognitionAlternatives.isEmpty {
                Menu {
                    ForEach(model.recognitionAlternatives, id: \.self) { candidate in
                        Button(candidate) { editing = false; model.chooseTranscript(candidate) }
                    }
                } label: {
                    Label("ほかの聞き取り候補", systemImage: "waveform").font(.subheadline).frame(minHeight: 44)
                }.tint(Color.mist)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
    }
    #endif

    private func action(_ title: String, _ icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.title2)
                Text(title).font(.footnote.bold())
            }.frame(maxWidth: .infinity, minHeight: 80).contentShape(Rectangle())
        }.tint(Color.mist)
    }
}

@MainActor
struct TrialResult: View {
    @ObservedObject var model: TrialSession
    let answer: TrialAnswer
    let rephrase: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.automaticStop { Text("14.8秒で自動停止しました。").font(.footnote) }
            HStack {
                Text(model.target.title + (model.example == nil ? "" : "・例文")).font(.footnote.bold()).foregroundStyle(Color.mist)
                if let route = model.resultRoute {
                    Text(route).font(.caption.bold()).padding(.horizontal, 9).padding(.vertical, 5)
                        .foregroundStyle(route == "Terra" ? Color.ink : Color.mist)
                        .background(route == "Terra" ? Color.iris : Color.ink, in: Capsule())
                }
                Spacer()
                if !model.checkOnly, answer.confirmed {
                    Button { model.play(answer.text) } label: {
                        Label("再生", systemImage: "play.fill").font(.subheadline).frame(minHeight: 44)
                    }
                }
            }
            if answer.confirmed {
                resultText(answer.text).font(.title.bold())
                if let reading = answer.reading {
                    resultText(reading).foregroundStyle(Color.mist)
                } else if answer.language != "en" {
                    Text("読みを確かめられないため、ピンインは表示・保存しません。").font(.footnote)
                }
            }
            if answer.requiresChoice && answer.confirmed {
                Button("意味を選び直す") { model.reconsider() }
                    .font(.subheadline).frame(minHeight: 44)
            } else if answer.requiresChoice {
                Text(answer.decision.prompt ?? "使う表現の意味を確認してください。")
                    .font(.subheadline.bold())
                if answer.originalAllowed {
                    candidate(0, label: "元の訳を確認して使う", text: answer.original)
                }
                ForEach(answer.decision.options.indices, id: \.self) { index in
                    let item = answer.decision.options[index]
                    candidate(index + 1, label: item.label, text: model.checkOnly ? item.text : nil)
                }
                Button(model.checkOnly ? "表示を消す" : "日本語を言い換える", action: rephrase)
                    .font(.subheadline).frame(minHeight: 44)
            }
            if !model.checkOnly && answer.confirmed {
                if let note = model.example?.note {
                    Text(note.usage).font(.subheadline).foregroundStyle(Color.mist)
                    if let reply = note.reply, let japanese = note.replyJapanese {
                        Text("返答例：\(reply)\n\(japanese)").font(.subheadline)
                    }
                }
                if model.readingDeck || model.deckNeedsReload || model.deck == nil {
                    TrialDeckStatus(model: model)
                } else if let card = model.savedCard {
                    Label("保存・ドリルに追加済み", systemImage: "checkmark.circle.fill")
                        .font(.footnote.bold()).foregroundStyle(Color.mint)
                    Button("この一言を練習") { model.practiceOne(card.id) }
                        .buttonStyle(TrialButton(primary: true))
                } else {
                    Button { model.save() } label: {
                        Label("ドリルに追加", systemImage: "plus")
                    }.buttonStyle(TrialButton(primary: true))
                }
            }
            if model.checkOnly { Text(model.timing).font(.caption.monospacedDigit()).foregroundStyle(Color.mist) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .background(Color.panel.opacity(0.8), in: RoundedRectangle(cornerRadius: 26))
    }

    @ViewBuilder private func resultText(_ value: String) -> some View {
        if model.checkOnly { Text(value) } else { Text(value).textSelection(.enabled) }
    }

    private func candidate(_ index: Int, label: String, text: String?) -> some View {
        Button { model.choose(index) } label: {
            HStack {
                Image(systemName: answer.selected == index ? "checkmark.circle.fill" : "circle")
                VStack(alignment: .leading, spacing: 5) {
                    Text(label).font(.subheadline.bold())
                    if let text { Text(text).font(.subheadline) }
                }.multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }.padding(12).background(Color.ink.opacity(0.7), in: RoundedRectangle(cornerRadius: 14))
        }.tint(Color.mist)
    }
}
