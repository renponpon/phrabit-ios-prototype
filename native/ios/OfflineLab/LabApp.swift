import SwiftUI
import UniformTypeIdentifiers
import Translation

private struct FixedReport: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let report: LabReport

    init(_ report: LabReport) { self.report = report }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try JSONEncoder().encode(report))
    }
}

@main
struct PhrabitOfflineLab: App {
    var body: some Scene {
        WindowGroup { LabScreen().preferredColorScheme(.dark) }
    }
}

@MainActor
private struct LabScreen: View {
    @StateObject private var model = LabModel()
    @Environment(\.scenePhase) private var scene
    @State private var exporting = false
    @State private var exportMessage = ""
    #if !PHRABIT_FIXED_LAB
    @State private var showVoice = false
    #endif

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(model.offline == true ? "通信経路なし" : model.offline == false ? "接続あり" : "接続を確認中",
                          systemImage: model.offline == true ? "airplane" : "network")
                    Text("翻訳はこの端末内だけで実行します。既存のアカウント・フレーズは使いません。")
                }
                preparation
                measurement
                results
                #if !PHRABIT_FIXED_LAB
                voice
                #endif
                cards
            }
            .navigationTitle("Phrabit 比較")
            .navigationBarTitleDisplayMode(.inline)
            .translationTask(model.preparation) { session in await model.download(session) }
            .onChange(of: scene) { _, state in
                if state == .background { model.backgrounded() }
            }
            .fileExporter(isPresented: $exporting, document: model.report.map { FixedReport($0) },
                          contentType: .json, defaultFilename: "Phrabit-Offline") { result in
                exportMessage = (try? result.get()) == nil ? "保存できませんでした。" : "固定文の結果を保存しました。"
            }
        }
    }

    @ViewBuilder private var preparation: some View {
        Section("1　接続中に言語を準備") {
            ForEach(LabTarget.allCases, id: \.rawValue) { target in
                Button { model.prepare(target) } label: {
                    Label("日本語 → " + target.title,
                          systemImage: model.ready.contains(target.rawValue) ? "checkmark.circle" : "arrow.down.circle")
                }
            }
            #if !PHRABIT_FIXED_LAB
            Button { model.prepareSpeech() } label: {
                Label("日本語の音声認識（任意）", systemImage: model.ready.contains("speech") ? "checkmark.circle" : "waveform")
            }
            #endif
            Text("3つの言語ボタンで速度優先と品質優先の準備を確認します。繁体字は普通話の表記で、広東語ではありません。")
                .font(.footnote)
        }.disabled(model.phase != .idle)
    }

    @ViewBuilder private var measurement: some View {
        Section("2　機内モードにして Wi-Fi もオフ") {
            Text("英語と簡体字は各30文、繁体字はマカオの4文。速度優先・品質優先で計128件を試します。端末によっては同じモデルが使われます。")
            Button("固定文を一括比較（マイクなし）") {
                exportMessage = ""
                model.measure()
            }.disabled(model.offline != true || model.phase != .idle || model.cases.isEmpty)
            if model.cases.isEmpty { Text("比較用の文を読み込めませんでした。") }
            if !model.message.isEmpty { Text(model.message).foregroundStyle(.mint) }
            if model.phase != .idle {
                Button("中止", role: .destructive) { model.cancel("中止しました。") }
            }
        }
    }

    @ViewBuilder private var results: some View {
        if let report = model.report {
            Section("共通20件　翻訳のみ") {
                ForEach(LabMode.allCases, id: \.rawValue) { mode in
                    let times = report.common(mode, cases: model.cases)
                    VStack(alignment: .leading) {
                        Text(mode.title + "　" + String(times.count) + " / 20 件")
                        if let median = LabReport.median(times), let p90 = LabReport.p90(times) {
                            Text("中央値 \(Int(median.rounded())) / p90 \(Int(p90.rounded())) ms")
                        } else { Text("測定なし") }
                    }
                }
            }
            Section("全例の内訳　各組の初回を集計から除く") {
                ForEach(LabMode.allCases, id: \.rawValue) { mode in
                    ForEach(LabTarget.allCases, id: \.rawValue) { target in
                        let rows = report.rows.filter { $0.mode == mode && $0.language == target.rawValue }
                        let times = rows.filter { !$0.first }.compactMap(\.translationMs)
                        DisclosureGroup {
                            ForEach(rows, id: \.id) { row in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(model.cases.first { $0.id == row.id }?.source ?? row.id)
                                    Text(row.text ?? (row.status == "missing" ? "要ダウンロード" : row.status == "unsupported" ? "非対応" : "翻訳失敗"))
                                    if let reading = row.reading { Text(reading).foregroundStyle(.mint) }
                                    if let time = row.translationMs {
                                        Text((row.first ? "初回 " : "") + "\(Int(time)) ms").foregroundStyle(.secondary)
                                    }
                                }.font(.footnote)
                            }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(target.title + "・" + mode.title)
                                if let median = LabReport.median(times), let p90 = LabReport.p90(times) {
                                    Text("\(times.count) 件　中央値 \(Int(median)) / p90 \(Int(p90)) ms").font(.footnote)
                                } else { Text("測定なし").font(.footnote) }
                            }
                        }
                    }
                }
                Text("普通話の多音字：\(LabReading.score(report.diagnostic)) / \(LabReading.probes.count) 箇所が参考読みに一致")
                Text("多音字は訳文とは別の固定例で判定しています。").font(.footnote)
                Button("固定文の結果をファイルに保存") { exporting = true }.disabled(model.phase != .idle)
                Text("「このiPhone内」を選んでください。固定文の結果だけを保存します。").font(.footnote)
                if !exportMessage.isEmpty { Text(exportMessage) }
            }
        }
    }

    #if !PHRABIT_FIXED_LAB
    @ViewBuilder private var voice: some View {
        Section("3　任意の音声試験") {
            Toggle("端末内でマイクを試す", isOn: $showVoice).disabled(model.phase != .idle)
            if showVoice {
                Text("例：最後のところだけ、もう少しゆっくり言ってもらえますか？").font(.footnote)
                Picker("言語", selection: $model.language) {
                    ForEach(LabTarget.allCases, id: \.rawValue) { Text($0.title).tag($0) }
                }.disabled(model.phase != .idle)
                Picker("方式", selection: $model.mode) {
                    ForEach(LabMode.allCases, id: \.rawValue) { Text($0.title).tag($0) }
                }.disabled(model.phase != .idle)
                if model.phase == .recording {
                    Button("停止して端末内で翻訳") { model.finishVoice() }
                    Button("録音を破棄", role: .destructive) { model.cancel("録音を破棄しました。") }
                } else {
                    Button("録音開始（14.8秒で破棄）") { model.beginVoice() }
                        .disabled(model.offline != true || model.phase != .idle)
                }
                if !model.message.isEmpty { Text(model.message).font(.footnote) }
                if !model.voiceResult.isEmpty { Text(model.voiceResult).foregroundStyle(.mint) }
            }
        }
    }
    #endif

    @ViewBuilder private var cards: some View {
        Section("言語未準備でも開ける例文・校正前") {
            ForEach(model.cases.filter { $0.card != nil }) { sample in
                if let card = sample.card {
                    DisclosureGroup(sample.source) {
                        Text(card.usage).font(.footnote)
                        Text(card.en)
                        Text(card.zh)
                        Text(card.traditional)
                        Text(card.reading).foregroundStyle(.mint)
                        DisclosureGroup("想定返答（例）") {
                            Text(card.reply.meaning)
                            Text(card.reply.en)
                            Text(card.reply.zh)
                            Text(card.reply.traditional)
                            Text(card.reply.reading).foregroundStyle(.mint)
                        }
                    }
                }
            }
        }
    }
}
