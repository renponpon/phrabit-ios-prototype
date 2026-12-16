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
                          contentType: .json, defaultFilename: model.report?.scores == nil ? "Phrabit-Offline" : "Phrabit-Quality") { result in
                exportMessage = (try? result.get()) == nil ? "保存できませんでした。" : "固定文の結果を保存しました。"
            }
        }
    }

    @ViewBuilder private var preparation: some View {
        Section("1　接続中に言語を準備") {
            Text("4.1で言語を準備済みなら、下の「2」へ進めます。").font(.footnote)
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
            Text("速度優先で元の64件と言い換え54件を翻訳します。普通話の読みは、調整に使った72か所と別の48か所を分けて比べます。")
            Button("改善版をまとめて検証（マイクなし）") {
                exportMessage = ""
                model.measureQuality()
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.offline != true || model.phase != .idle || model.cases.isEmpty || model.quality == nil)
            if model.quality == nil { Text("改善版の判定を読み込めませんでした。前回の比較は利用できます。") }
            if model.cases.isEmpty { Text("比較用の文を読み込めませんでした。") }
            if !model.message.isEmpty { Text(model.message).foregroundStyle(.mint) }
            if model.phase != .idle {
                Button("中止", role: .destructive) { model.cancel("中止しました。") }
            }
            DisclosureGroup("前回と同じ比較をする場合") {
                Text("元の64件を速度優先・品質優先で測ります。画面上の前の結果は消えます。")
                Button("元の128件を比較") {
                    exportMessage = ""
                    model.measure()
                }.disabled(model.offline != true || model.phase != .idle || model.cases.isEmpty)
            }
        }
    }

    @ViewBuilder private var results: some View {
        if let report = model.report {
            Section("結果の書き出し") {
                Button("固定文の結果をファイルに保存") { exporting = true }.disabled(model.phase != .idle)
                Text("「このiPhone内」を選んでください。言い換えボタンの選択は記録しません。").font(.footnote)
                if !exportMessage.isEmpty { Text(exportMessage) }
            }
            if let scores = report.scores {
                QualityResults(rows: report.rows, cases: model.cases + (model.quality?.extras ?? []), scores: scores)
            } else {
                previousResults(report)
            }
        }
    }

    @ViewBuilder private func previousResults(_ report: LabReport) -> some View {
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

private struct QualityResults: View {
    let rows: [LabReading]
    let cases: [LabCase]
    let scores: [LabPronunciation]
    @State private var language = "zh"
    @State private var onlyChanges = true

    private var visible: [LabReading] {
        rows.filter { row in
            guard row.language == language else { return false }
            guard onlyChanges, let decision = row.decision, decision.prompt == nil else { return true }
            guard let reading = decision.reading else { return false }
            return reading.changes > 0 || reading.text == nil
        }
    }

    var body: some View {
        Section("意味と読みの確認") {
            let alerts = rows.filter { $0.decision?.prompt != nil }.count
            let readings = rows.compactMap { $0.decision?.reading }
            let adjusted = readings.filter { $0.changes > 0 && $0.text != nil }.count
            let withheld = readings.filter { $0.text == nil }.count
            Text("意味の確認 \(alerts) 件・読みの補正 \(adjusted) 件・読みの保留 \(withheld) 件")
            if let median = LabReport.median(rows.filter { !$0.first }.compactMap(\.reviewMs)) {
                Text("判定の処理時間・中央値 \(median, specifier: "%.2f") ms（翻訳・最初の1件を除く）").font(.footnote)
            }
            Text("確認の案内は誤訳の確定ではありません。選んだ言い換えも練習には追加しません。").font(.footnote)
            Picker("表示言語", selection: $language) {
                ForEach(LabTarget.allCases, id: \.rawValue) { target in
                    Text(target.title).tag(target.rawValue)
                }
            }
            Toggle("確認・補正・未取得のある文だけ", isOn: $onlyChanges)
            if visible.isEmpty { Text("該当する文はありません。") }
            ForEach(visible, id: \.id) { row in
                if let sample = cases.first(where: { $0.id == row.id }) {
                    DisclosureGroup(sample.source) {
                        QualityExample(row: row)
                    }.id(row.language + ":" + row.id)
                }
            }
        }
        Section("普通話の読み・別の固定問題") {
            scoreLine("前回と同じ問題", prefix: "base-")
            scoreLine("追加", prefix: "pin-")
            scoreLine("追加・繁体字", prefix: "trad-")
            scoreLine("調整に使っていない別の問題", prefix: "extra-")
            Text("補正前 → 補正後。各文の指定の1文字で照合します。保留・未取得も分母に含めます。").font(.footnote)
        }
    }

    private func scoreLine(_ title: String, prefix: String) -> some View {
        let group = scores.filter { $0.id.hasPrefix(prefix) }
        let before = group.filter { $0.original == $0.expected }.count
        let after = group.filter { $0.proposed == $0.expected }.count
        let held = group.filter { $0.proposed == nil }.count
        let worse = group.filter { $0.original == $0.expected && $0.proposed != nil && $0.proposed != $0.expected }.count
        return VStack(alignment: .leading) {
            Text("\(title)　\(before) → \(after) / \(group.count) 一致")
            if held > 0 { Text("保留・未取得 \(held) 件").foregroundStyle(.secondary) }
            if worse > 0 { Text("一致から誤った読みに変化 \(worse) 件").foregroundStyle(.orange) }
        }
    }
}

private struct QualityExample: View {
    let row: LabReading
    @State private var selection: String?

    var body: some View {
        if let decision = row.decision, let original = row.text {
            if let prompt = decision.prompt {
                Text(prompt).foregroundStyle(.orange)
                if !decision.options.isEmpty {
                    Text("伝えたい意味を選ぶと、言い換え例が表示されます。").font(.footnote)
                }
                ForEach(decision.options, id: \.label) { option in
                    Button(option.label) {
                        selection = selection == option.label ? nil : option.label
                    }.buttonStyle(.bordered)
                    if selection == option.label {
                        Text("選んだ意味での言い換え例・校正前").font(.caption)
                        Text(option.text)
                        if let reading = option.reading { Text(reading).foregroundStyle(.mint) }
                    }
                }
                DisclosureGroup("元の自動翻訳を確認") { translation(original, decision) }
            } else {
                translation(original, decision)
            }
        } else {
            Text(row.status == "missing" ? "要ダウンロード" : row.status == "unsupported" ? "非対応" : "翻訳失敗")
        }
    }

    @ViewBuilder private func translation(_ original: String, _ decision: LabDecision) -> some View {
        Text(original)
        if let reading = decision.reading {
            if let candidate = reading.text {
                Text(reading.changes > 0 ? "ピンイン候補・補正あり" : "ピンイン候補").font(.caption)
                Text(candidate).foregroundStyle(.mint)
            } else {
                let reason = reading.uncertain.isEmpty ? "文字と音節を照合できません" : "「" + reading.uncertain.joined(separator: "・") + "」の読みが不確かです"
                Text(reason + "。表示を保留しました。").foregroundStyle(.orange)
            }
            if reading.changes > 0, reading.text != nil, let raw = row.reading {
                DisclosureGroup("補正前の読み") { Text(raw) }
            }
        }
    }
}
