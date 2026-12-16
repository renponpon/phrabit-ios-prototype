import Foundation
import Network
import SwiftUI
import UniformTypeIdentifiers

struct TrialSample: Decodable {
    let id: String
    let language: String
    let source: String

    static func load(_ data: Data) throws -> [Self] {
        let samples = try JSONDecoder().decode([Self].self, from: data)
        guard samples.count == 48, Set(samples.map(\.source)).count == 48,
              samples.enumerated().allSatisfy({ index, item in
                  item.id == String(format: "q%02d", index + 1) && (1...120).contains(item.source.utf16.count) &&
                      item.language == (index < 24 ? "en" : index < 40 ? "zh" : "traditional")
              }) else { throw TrialIssue.input }
        return samples
    }
}

struct TrialObservation: Encodable {
    let id: String
    let text: String?
    let reading: String?
    let elapsedMs: Double?
    let failure: String?

    init(_ sample: TrialSample, answer: TrialAnswer, elapsedMs: Double) {
        id = sample.id
        text = answer.original
        reading = answer.reading
        self.elapsedMs = elapsedMs
        failure = nil
    }

    init(_ sample: TrialSample, failure: String, elapsedMs: Double? = nil) {
        id = sample.id
        text = nil
        reading = nil
        self.elapsedMs = elapsedMs
        self.failure = failure
    }
}

private struct TrialOutput: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    private struct Payload: Encodable {
        let schema = "phrabit-fixed-trial-1"
        let rows: [TrialObservation]
    }
    let rows: [TrialObservation]
    init(rows: [TrialObservation]) { self.rows = rows }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard rows.count == 48 else { throw TrialIssue.response }
        return FileWrapper(regularFileWithContents: try JSONEncoder().encode(Payload(rows: rows)))
    }
}

@MainActor
private final class TrialBenchmark: ObservableObject {
    @Published private(set) var rows: [TrialObservation] = []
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
        monitor.pathUpdateHandler = { [weak self] path in
            let disconnected = path.status == .unsatisfied
            Task { @MainActor in
                guard let self else { return }
                self.offline = disconnected
                if self.running && !disconnected { self.cancel("通信が戻ったため中止しました。") }
            }
        }
        monitor.start(queue: DispatchQueue(label: "TrialBenchmarkPath"))
    }

    deinit { monitor.cancel() }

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
        guard !running, offline, let url = Bundle.main.url(forResource: "TrialSamples", withExtension: "json"),
              let directory = Bundle.main.resourceURL, let data = try? Data(contentsOf: url),
              let samples = try? TrialSample.load(data), let rules = try? TrialRules(directory: directory) else {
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
                for (index, sample) in samples.enumerated() {
                    try self.check(ticket)
                    defer { self.completed = index + 1 }
                    guard let language = LabTarget(rawValue: sample.language) else { throw TrialIssue.unavailable }
                    if blocked == sample.language {
                        pending.append(TrialObservation(sample, failure: "skipped"))
                        continue
                    }
                    self.watch(ticket)
                    self.message = language.title + "・\(index + 1) / 48"
                    let start = ContinuousClock.now
                    func elapsed() -> Double {
                        let duration = start.duration(to: ContinuousClock.now).components
                        return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
                    }
                    do {
                        let text = try await self.translator.translate(sample.source, target: language)
                        try self.check(ticket)
                        let result = try rules.review(sample.source, language: sample.language, translation: text)
                        pending.append(TrialObservation(sample, answer: result, elapsedMs: elapsed()))
                    } catch {
                        try self.check(ticket)
                        let reason = error as? TrialIssue
                        let status = reason == .missing ? "missing" : reason == .unavailable ? "unsupported" : "failed"
                        pending.append(TrialObservation(sample, failure: status, elapsedMs: elapsed()))
                        let consecutive = index > 0 && samples[index - 1].language == sample.language &&
                            pending[index - 1].failure == "failed"
                        if reason == .missing || reason == .unavailable || consecutive {
                            blocked = sample.language
                        }
                        self.translator.reset()
                    }
                }
                try self.check(ticket)
                self.rows = pending
                self.running = false
                let count = self.rows.filter { $0.text != nil }.count
                self.cancel("訳を取得：\(count) / 48。正解数ではありません。")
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

    var body: some View {
        NavigationStack {
            List {
                Section("新しい固定文・録音なし") {
                    Text("英語24・簡体字16・繁体字8。先に「言語と音声の準備」で3言語を準備し、機内モードでWi-Fiも切ります。")
                    Label(test.offline ? "通信経路なし" : "接続中または確認中",
                          systemImage: test.offline ? "airplane" : "network")
                    if test.running {
                        ProgressView(value: Double(test.completed), total: 48)
                        Button("中止") { test.cancel("中止しました。") }
                    } else {
                        Button("48文を一括測定") { exportMessage = ""; test.start() }
                            .disabled(!test.offline)
                    }
                    if !test.message.isEmpty { Text(test.message) }
                }
                if test.rows.count == 48 && !test.running {
                    Section("端末内の処理時間") {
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
                    Section {
                        Button("固定文の結果をファイルに保存") { exporting = true }
                        if !exportMessage.isEmpty { Text(exportMessage) }
                    } footer: {
                        Text("固定文の訳・読み・時間と取得状況だけです。録音や入力した文、保存カードは含みません。")
                    }
                }
            }
            .navigationTitle("翻訳を比較").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("閉じる") { dismiss() } }
            .onDisappear { test.cancel("") }
            .onChange(of: scene) { _, state in
                if test.running && state != .active { test.cancel("画面を離れたため中止しました。") }
            }
            .fileExporter(isPresented: $exporting, document: TrialOutput(rows: test.rows), contentType: .json,
                          defaultFilename: "Phrabit-Fixed-48") { result in
                exportMessage = (try? result.get()) == nil ? "保存していません。" : "固定文の結果を保存しました。"
            }
        }
    }
}
