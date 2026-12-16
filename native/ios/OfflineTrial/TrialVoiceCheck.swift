import AVFoundation
import SwiftUI

@MainActor
struct TrialVoiceCheck: View {
    @ObservedObject var test: TrialBenchmark
    @StateObject private var model = TrialSession(checkOnly: true)
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var index = 0

    private var id: String { TrialSample.voiceIDs[index] }
    private var attempts: [TrialVoiceScore] { test.voice.filter { $0.id == id } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let prompt = test.samples.first(where: { $0.id == id }),
                       let reference = test.rows.first(where: { $0.id == id }) {
                        Text("\(index + 1) / 3 ・ \(LabTarget(rawValue: prompt.language)?.title ?? "")")
                            .font(.headline).foregroundStyle(Color.mist)
                        Text(prompt.source).font(.title2.bold())
                        if !test.readyForVoice {
                            Text("機内モードにしてWi-Fiを切ってください。")
                        } else if model.idle {
                            Text("「録音中」と出たら、上の日本語だけを読んでください。14.8秒で自動停止します。")
                            if attempts.count < 3 {
                                Button(attempts.isEmpty ? "この文を録音" : "もう一度録音") {
                                    model.measure(prompt, reference: reference, offline: { [test] in test.readyForVoice }) {
                                        [test] score in test.append(score)
                                    }
                                }.buttonStyle(TrialButton(primary: true))
                            } else {
                                Text("この文は3回試しました。")
                            }
                        } else {
                            Text(model.phase.rawValue).font(.headline).foregroundStyle(Color.mist)
                            if model.phase == .recording {
                                Button("停止して翻訳") { model.finishVoice() }.buttonStyle(TrialButton(primary: true))
                            }
                            Button("中止して破棄") { model.clearMeasurement("破棄しました。") }
                                .buttonStyle(TrialButton())
                        }
                        if model.idle {
                            if !model.message.isEmpty { Text(model.message) }
                            if let last = attempts.last { comparison(last) }
                            if let answer = model.answer {
                                TrialResult(model: model, answer: answer) { model.clearMeasurement() }
                            }
                            navigation
                        }
                    } else {
                        Text("お題を読み込めません。固定文をもう一度測定してください。")
                    }
                    Text("処理はこの端末だけです。録音は認識のため開いた時点で削除します。判定と時間の保存は、戻った画面で選べます。")
                        .font(.footnote).foregroundStyle(Color.mist)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .id(index)
            .background(Color.ink.ignoresSafeArea()).foregroundStyle(.white)
            .navigationTitle("声で確認").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("閉じる") { model.clearMeasurement(); dismiss() } }
            .overlay { if scene != .active { Color.ink.ignoresSafeArea() } }
        }
        .interactiveDismissDisabled(!model.idle)
        .onChange(of: scene, initial: true) { _, value in model.scene(value) }
        .onAppear {
            test.stopOnConnection = { [weak model] in
                model?.clearMeasurement("通信が戻ったため中止しました。")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               type == AVAudioSession.InterruptionType.began.rawValue, !model.idle {
                model.clearMeasurement("マイクが中断されたため音声を破棄しました。")
            }
        }
        .onDisappear {
            test.stopOnConnection = nil
            model.clearMeasurement()
        }
    }

    @ViewBuilder private func comparison(_ score: TrialVoiceScore) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("直近の確認（この文は\(attempts.count)回）").font(.headline)
            if let matched = score.matchesPrompt {
                Text(matched ? "日本語はお題と一致" : "日本語の表記がお題と異なります。訳の比較はしません。")
                if let same = score.matchesTranslation {
                    Text(same ? "元の訳は固定文と一致" : "元の訳は固定文と異なります。")
                } else if matched {
                    Text("固定文の訳がないため、訳の一致は判定できません。")
                }
                if let same = score.matchesReading {
                    Text(same ? "元の訳のピンインは固定文と一致" : "元の訳のピンインは固定文と異なります。")
                }
                if score.needsReview == true { Text("意味の確認が必要です。候補を選んでも、判定は元の訳に対するものです。") }
                Text("日本語は句読点・空白の違いを除きます。一致は正解を保証しません。").font(.caption)
            } else if let failure = score.failure {
                switch failure {
                case .microphone: Text("録音の準備・開始ができませんでした。")
                case .recognition: Text("録音した日本語を認識できませんでした。")
                case .translation: Text("日本語の認識後、訳や読みの処理に失敗しました。")
                }
            }
        }.foregroundStyle(Color.mist)
    }

    private var navigation: some View {
        HStack {
            if index > 0 {
                Button("前の文") { model.clearMeasurement(); index -= 1 }.buttonStyle(TrialButton())
            }
            if index < TrialSample.voiceIDs.count - 1 {
                Button(attempts.isEmpty ? "この文を飛ばす" : "次の文") {
                    model.clearMeasurement()
                    index += 1
                }.buttonStyle(TrialButton())
            } else {
                Button("結果の保存へ") { model.clearMeasurement(); dismiss() }.buttonStyle(TrialButton(primary: true))
            }
        }
    }
}
