import Foundation
import Network
import SwiftUI
import UniformTypeIdentifiers

private struct TrialOutput: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let rows: [TrialObservation]
    let voice: [TrialVoiceScore]?
    init(rows: [TrialObservation], voice: [TrialVoiceScore]?) {
        self.rows = rows
        self.voice = voice
    }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let data = try TrialMeasurement(rows: rows, voice: voice)
        return FileWrapper(regularFileWithContents: try JSONEncoder().encode(data))
    }
}

@MainActor
final class TrialBenchmark: ObservableObject {
    let samples: [TrialSample]
    @Published private(set) var rows: [TrialObservation] = []
    @Published private(set) var voice: [TrialVoiceScore] = []
    var stopOnConnection: (() -> Void)?
    @Published private(set) var completed = 0
    @Published private(set) var offline = false
    @Published private(set) var running = false
    @Published private(set) var message = ""
    private let monitor = NWPathMonitor()
    private let translator = TrialTranslator()
    private var task: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var run = UUID()

    init() {
        samples = Bundle.main.resourceURL.flatMap { try? TrialSample.load(directory: $0) } ?? []
        monitor.pathUpdateHandler = { [weak self] path in
            let disconnected = path.status == .unsatisfied
            Task { @MainActor in
                guard let self else { return }
                self.offline = disconnected
                if !disconnected {
                    self.stopOnConnection?()
                    if self.running { self.cancel("通信が戻ったため中止しました。") }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "TrialBenchmarkPath"))
    }

    deinit { monitor.cancel() }

    var readyForVoice: Bool {
        !running && rows.count == 96 && offline && monitor.currentPath.status == .unsatisfied
    }

    func append(_ score: TrialVoiceScore) {
        guard readyForVoice, TrialSample.voiceIDs.contains(score.id), voice.filter({ $0.id == score.id }).count < 3 else { return }
        voice.append(score)
    }

    func cancel(_ reason: String) {
        run = UUID()
        task?.cancel()
        watchdog?.cancel()
        task = nil
        watchdog = nil
        translator.reset()
        message = running && !rows.isEmpty ? reason + " 前回の完了結果を残しています。" : reason
        running = false
    }

    private func check(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard run == ticket, offline, monitor.currentPath.status == .unsatisfied else { throw CancellationError() }
    }

    private func watch(_ ticket: UUID) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard self?.run == ticket else { return }
            self?.cancel("30秒間応答がありません。言語の準備状況を確認してください。")
        }
    }

    func start() {
        guard !running, offline, samples.count == 96,
              let directory = Bundle.main.resourceURL, let rules = try? TrialRules(directory: directory) else {
            message = "比較用の固定文を読み込めません。"
            return
        }
        let ticket = UUID()
        run = ticket
        running = true
        completed = 0
        message = ""
        task = Task { [weak self] in
            guard let self else { return }
            do {
                var blocked: String?
                var pending: [TrialObservation] = []
                for (index, sample) in self.samples.enumerated() {
                    try self.check(ticket)
                    defer { self.completed = index + 1 }
                    if index == 48 {
                        self.translator.reset()
                        blocked = nil
                    }
                    guard let language = LabTarget(rawValue: sample.language) else { throw TrialIssue.unavailable }
                    if blocked == sample.language {
                        pending.append(TrialObservation(sample, failure: "skipped"))
                        continue
                    }
                    self.watch(ticket)
                    self.message = (index < 48 ? "新規 " : "前回 ") + language.title + "・\(index % 48 + 1) / 48"
                    let start = ContinuousClock.now
                    func elapsed() -> Double {
                        let duration = start.duration(to: ContinuousClock.now).components
                        return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
                    }
                    do {
                        let text = try await self.translator.translate(sample.source, target: language)
                        try self.check(ticket)
                        let result = try rules.review(sample.source, language: sample.language, translation: text)
                        pending.append(try TrialObservation(sample, answer: result, elapsedMs: elapsed()))
                    } catch {
                        try self.check(ticket)
                        let reason = error as? TrialIssue
                        let status = reason == .missing ? "missing" : reason == .unavailable ? "unsupported" : "failed"
                        pending.append(TrialObservation(sample, failure: status, elapsedMs: elapsed()))
                        let consecutive = index > 0 && self.samples[index - 1].language == sample.language &&
                            pending[index - 1].failure == "failed"
                        if reason == .missing || reason == .unavailable || consecutive {
                            blocked = sample.language
                        }
                        self.translator.reset()
                    }
                }
                try self.check(ticket)
                self.rows = pending
                self.voice = []
                self.running = false
                let fresh = pending.prefix(48).filter { $0.text != nil }.count
                let baseline = pending.suffix(48).filter { $0.text != nil }.count
                self.cancel("訳を取得：新規 \(fresh)/48・前回 \(baseline)/48。正解数ではありません。")
            } catch {
                if self.run == ticket { self.cancel("測定を中止しました。通信を切った状態でお試しください。") }
            }
        }
    }
}

@MainActor
struct TrialBenchmarkScreen: View {
    @StateObject private var test = TrialBenchmark()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var exporting = false
    @State private var exportMessage = ""
    @State private var checkingVoice = false
    @State private var includeVoice = false
    @State private var confirmingRestart = false

    private func start() {
        exportMessage = ""
        includeVoice = false
        test.start()
    }

    var body: some View {
        NavigationStack {
            List {
                Section("1. 固定文を一括測定・録音なし") {
                    Text("「言語と音声の準備」で3言語と日本語音声を準備し、機内モードにしてWi-Fiも切ります。新規48文の後に前回の48文をもう一度測ります。")
                    Label(test.offline ? "通信経路なし" : "接続中または確認中",
                          systemImage: test.offline ? "airplane" : "network")
                    if test.running {
                        ProgressView(value: Double(test.completed), total: 96)
                        Button("中止") { test.cancel("中止しました。") }
                    } else {
                        Button(test.rows.isEmpty ? "新規48文と前回48文を測定" : "固定文を再測定") {
                            if test.voice.isEmpty { start() } else { confirmingRestart = true }
                        }.disabled(!test.offline)
                            .confirmationDialog("再測定が完了すると、今の音声結果は消えます。", isPresented: $confirmingRestart,
                                                titleVisibility: .visible) {
                                Button("再測定する", role: .destructive) { start() }
                            }
                    }
                    if !test.message.isEmpty { Text(test.message) }
                }
                if test.rows.count == 96 && !test.running {
                    Section("2. 声で3文を試す・任意") {
                        Text("表示された例文を1つずつ読みます。録音は各回ボタンを押したときだけです。")
                        Button(test.voice.isEmpty ? "音声の確認へ" : "音声の結果・再試行") {
                            exportMessage = ""
                            checkingVoice = true
                        }.disabled(!test.readyForVoice)
                        if !test.voice.isEmpty {
                            let heard = Set(test.voice.filter { $0.matchesPrompt == true }.map(\.id)).count
                            Text("日本語が一致したお題 \(heard)/3 ・ 全\(test.voice.count)回")
                        }
                    }
                    Section {
                        if !test.voice.isEmpty {
                            Toggle("音声の判定・時間も含める", isOn: $includeVoice)
                        }
                        Button("確認結果を1ファイルに保存") { exporting = true }
                        if !exportMessage.isEmpty { Text(exportMessage) }
                    } header: {
                        Text("3. 結果を保存")
                    } footer: {
                        Text("固定文の訳・補正前後の読み・確認の有無・時間と取得状況を保存します。録音・認識文・声からの訳や読み・保存カードは含みません。")
                    }
                    Section("新規48文の端末内処理時間") {
                        ForEach(LabTarget.allCases, id: \.rawValue) { target in
                            let range = target == .en ? 0..<24 : target == .zh ? 24..<40 : 40..<48
                            let values = test.rows.dropFirst(range.lowerBound).prefix(range.count)
                            let warm = values.dropFirst().filter { $0.text != nil }.compactMap(\.elapsedMs)
                            VStack(alignment: .leading) {
                                Text("\(target.title)　取得 \(values.filter { $0.text != nil }.count) / \(values.count)")
                                if let first = values.first, first.text != nil, let time = first.elapsedMs {
                                    Text("先頭 \(Int(time.rounded())) ms")
                                } else { Text("先頭の訳を取得できませんでした。") }
                                if let median = LabReport.median(warm) {
                                    Text("2件目以降の中央値 \(Int(median.rounded())) ms")
                                }
                            }
                        }
                        Text("言語確認から訳・読み・意味の確認まで。起動・音声・画面描画は含みません。").font(.footnote)
                    }
                }
            }
            .navigationTitle("翻訳を比較").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("閉じる") { dismiss() } }
            .sheet(isPresented: $checkingVoice) { TrialVoiceCheck(test: test) }
            .onDisappear { test.cancel("") }
            .onChange(of: scene) { _, state in
                if test.running && state != .active { test.cancel("画面を離れたため中止しました。") }
            }
            .fileExporter(isPresented: $exporting,
                          document: TrialOutput(rows: test.rows, voice: includeVoice ? test.voice : nil),
                          contentType: .json, defaultFilename: "Phrabit-Recheck") { result in
                exportMessage = (try? result.get()) == nil ? "保存していません。" : "結果を保存しました。"
            }
        }
    }
}
