import SwiftUI

private struct TrialDetails: View {
    let phrase: TrialPhrase
    let showSource: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showSource { Text(phrase.source).foregroundStyle(Color.mist) }
            Text(phrase.text).font(.title2.bold()).textSelection(.enabled)
            if let reading = phrase.reading { Text(reading).foregroundStyle(Color.mist) }
            if phrase.note.confidence != .none {
                VStack(alignment: .leading, spacing: 10) {
                    Text(phrase.note.confidence == .matched ? "使い方・想定返答" : "表現のヒント")
                        .font(.subheadline.bold()).foregroundStyle(Color.mist)
                    Text(phrase.note.usage).font(.subheadline)
                    if let reply = phrase.note.reply, let japanese = phrase.note.replyJapanese {
                        Divider()
                        Text("返答例").font(.caption.bold()).foregroundStyle(Color.mist)
                        Text(reply).font(.body.bold())
                        Text(japanese).font(.subheadline)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    .background(Color.ink.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
            } else {
                Text("この表現に合う端末内の解説はまだありません。").font(.footnote).foregroundStyle(Color.mist)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
struct TrialLibrary: View {
    @ObservedObject var model: TrialSession
    @State private var query = ""
    @State private var expanded: UUID?
    @State private var deleting: TrialCard?

    private var cards: [TrialCard] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (model.deck?.cards ?? []).filter { card in
            let phrase = card.phrase
            return phrase.language == model.target.rawValue &&
                (words.isEmpty || [phrase.source, phrase.text, phrase.reading ?? ""].contains { value in
                    value.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                })
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                TrialLanguage(model: model).frame(maxWidth: 156)
                Spacer()
                Button("消去") { query = "" }.font(.subheadline).disabled(query.isEmpty)
            }
            TextField("日本語・翻訳・読みで検索", text: $query)
                .padding(14).background(Color.panel, in: RoundedRectangle(cornerRadius: 16))
            if model.readingDeck {
                ProgressView("カードを読み込んでいます…")
                Spacer()
            } else if model.deck == nil {
                Text(TrialIssue.persistence.rawValue)
                Spacer()
            } else if cards.isEmpty {
                Text(query.isEmpty ? "翻訳したフレーズをドリルに追加すると、ここに残ります。" : "該当するフレーズはありません。")
                    .foregroundStyle(Color.mist).font(.subheadline).padding()
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(cards) { card in row(card) }
                    }
                }.scrollDismissesKeyboard(.interactively)
            }
        }.padding(.horizontal, 16)
        .alert(item: $deleting) { card in
            Alert(title: Text("このフレーズを削除しますか？"),
                  message: Text("この端末の保存とドリルから削除します。"),
                  primaryButton: .destructive(Text("削除")) { model.remove(card.id) },
                  secondaryButton: .cancel(Text("キャンセル")))
        }
    }

    private func row(_ card: TrialCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { expanded = expanded == card.id ? nil : card.id } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(card.phrase.source).font(.subheadline).foregroundStyle(Color.mist)
                        if expanded != card.id {
                            Text(card.phrase.text).font(.headline)
                            if let reading = card.phrase.reading { Text(reading).font(.footnote).foregroundStyle(Color.mist) }
                        }
                    }.multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Text(card.stage).font(.caption.bold()).padding(8).background(Color.ink, in: Capsule())
                    Image(systemName: expanded == card.id ? "chevron.up" : "chevron.down").font(.caption2)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded == card.id {
                TrialDetails(phrase: card.phrase, showSource: false)
                HStack(spacing: 24) {
                    Spacer()
                    Button { model.play(card.phrase.text) } label: { Label("再生", systemImage: "play.fill") }
                    Button("削除", role: .destructive) { deleting = card }
                }.font(.subheadline).frame(minHeight: 44)
            }
        }.padding(16).background(Color.panel.opacity(0.76), in: RoundedRectangle(cornerRadius: 22))
    }
}

@MainActor
struct TrialPractice: View {
    @ObservedObject var model: TrialSession
    @State private var revealed: UUID?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                TrialLanguage(model: model).frame(maxWidth: 150)
                Spacer()
                Text("累計 \(model.deck?.studyDays.count ?? 0) 日").font(.footnote).foregroundStyle(Color.mist)
            }
            if let deck = model.deck {
                TimelineView(.periodic(from: Date(), by: 30)) { clock in
                    if let card = deck.next(language: model.target.rawValue, now: max(Date(), clock.date)) {
                        practice(card)
                    } else {
                        let empty = !deck.cards.contains { $0.phrase.language == model.target.rawValue }
                        VStack(spacing: 16) {
                            Text(empty ? "まだカードはありません" : "今回の対象カードはありません").font(.headline)
                            if !deck.studyDays.isEmpty {
                                let days = deck.week(at: clock.date)
                                Text("今週の学習　\(days.filter { $0 }.count) 日").font(.subheadline.bold())
                                HStack(spacing: 4) {
                                    ForEach(days.indices, id: \.self) { index in
                                        let label = ["月", "火", "水", "木", "金", "土", "日"][index]
                                        VStack(spacing: 6) {
                                            Text(label)
                                            Text(days[index] ? "✓" : "−")
                                        }.font(.footnote.bold()).frame(maxWidth: .infinity).padding(.vertical, 8)
                                            .background(days[index] ? Color.mint.opacity(0.18) : Color.ink, in: RoundedRectangle(cornerRadius: 10))
                                            .accessibilityElement(children: .ignore)
                                            .accessibilityLabel(label + (days[index] ? "曜日、学習済み" : "曜日、記録なし"))
                                    }
                                }.padding(.horizontal)
                            }
                            Text(empty ? "翻訳画面の「ドリルに追加」から始めましょう。" : "復習予定が来たら、また練習できます。")
                                .font(.subheadline).foregroundStyle(Color.mist)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.panel.opacity(0.7), in: RoundedRectangle(cornerRadius: 25))
                    }
                }
            } else if model.readingDeck {
                ProgressView("カードを読み込んでいます…")
                Spacer()
            } else {
                Text(TrialIssue.persistence.rawValue)
                Spacer()
            }
        }.padding(.horizontal, 12)
            .onChange(of: model.target.rawValue) { _, _ in revealed = nil }
    }

    private func practice(_ card: TrialCard) -> some View {
        VStack(spacing: 10) {
            Group {
                if revealed == card.id {
                    ScrollView {
                        VStack(alignment: .leading) {
                            Button { model.play(card.phrase.text) } label: { Label("再生", systemImage: "play.fill") }
                                .frame(minHeight: 44)
                            TrialDetails(phrase: card.phrase, showSource: true)
                        }.padding(20)
                    }
                } else {
                    Button { revealed = card.id } label: {
                        VStack(spacing: 24) {
                            Text(card.phrase.source).font(.title.bold()).lineSpacing(6)
                            Text("タップして確認").font(.subheadline).foregroundStyle(Color.mist)
                        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.panel, in: RoundedRectangle(cornerRadius: 26))
            if revealed == card.id {
                HStack {
                    ForEach(TrialCard.Grade.allCases, id: \.self) { grade in
                        Button {
                            revealed = nil
                            model.grade(card.id, grade)
                        } label: {
                            VStack(spacing: 3) {
                                Text(grade.rawValue).font(.headline)
                                Text(grade == .retry ? "出ない" : grade == .good ? "出た" : "反射")
                                    .font(.footnote.bold()).foregroundStyle(grade == .retry ? Color.pink : grade == .good ? Color.yellow : Color.mint)
                            }.frame(maxWidth: .infinity, minHeight: 54)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
