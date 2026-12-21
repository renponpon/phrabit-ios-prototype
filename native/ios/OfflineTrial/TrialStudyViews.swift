import SwiftUI

@MainActor
struct TrialDeckStatus: View {
    @ObservedObject var model: TrialSession

    var body: some View {
        if model.readingDeck {
            ProgressView("保存したフレーズを読み込んでいます…").font(.subheadline)
        } else {
            VStack(spacing: 12) {
                Text(TrialIssue.persistence.rawValue).font(.subheadline)
                Button("保存内容を読み直す") { model.reloadDeck() }.buttonStyle(TrialButton())
            }.padding(16).background(Color.ink.opacity(0.6), in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

private struct TrialDetails: View {
    let phrase: TrialPhrase
    let showSource: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showSource { Text(phrase.source).foregroundStyle(Color.mist) }
            Text(phrase.text).font(.title2.bold()).textSelection(.enabled)
            if let reading = phrase.reading { Text(reading).textSelection(.enabled).foregroundStyle(Color.mist) }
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
    @State private var dueOnly = false

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                TrialLanguage(model: model).frame(maxWidth: 156)
                Spacer()
                Button("絞り込みを解除") { query = ""; dueOnly = false }
                    .font(.footnote).frame(minHeight: 44).disabled(query.isEmpty && !dueOnly)
            }
            if let deck = model.deck, !model.deckNeedsReload {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.mist)
                    TextField(model.target == .en ? "日本語・英語で検索" : "日本語・翻訳・ピンインで検索", text: $query)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44) }
                            .accessibilityLabel("検索語を消す")
                    }
                }.padding(.horizontal, 14).frame(minHeight: 48)
                    .background(Color.panel, in: RoundedRectangle(cornerRadius: 16))
                if model.lastRemoval != nil {
                    HStack {
                        Text("1件削除しました")
                        Spacer()
                        Button("元に戻す") { model.undoRemoval() }.frame(minHeight: 44)
                    }.font(.subheadline).padding(.horizontal, 12).background(Color.panel, in: RoundedRectangle(cornerRadius: 14))
                }
                TimelineView(.periodic(from: Date(), by: 30)) { clock in
                    list(deck, now: max(Date(), clock.date))
                }
            } else {
                TrialDeckStatus(model: model)
                Spacer()
            }
        }.padding(.horizontal, 16)
        .onChange(of: model.deckNeedsReload) { _, failed in
            if failed { expanded = nil; deleting = nil }
        }
        .onChange(of: model.target.rawValue) { _, _ in
            expanded = nil
            deleting = nil
            query = ""
            dueOnly = false
        }
        .alert(item: $deleting) { card in
            Alert(title: Text("このフレーズを削除しますか？"),
                  message: Text("この端末の保存とドリルから削除します。"),
                  primaryButton: .destructive(Text("削除")) { model.remove(card.id) },
                  secondaryButton: .cancel(Text("キャンセル")))
        }
    }

    private func list(_ deck: TrialDeck, now: Date) -> some View {
        let all = deck.cards.filter { $0.phrase.language == model.target.rawValue }
        let due = all.filter { $0.due <= now }
        let matches = (dueOnly ? due : all).filter { $0.matches(query) }
        return VStack(spacing: 12) {
            Picker("保存フレーズの表示", selection: $dueOnly) {
                Text("すべて \(all.count)").tag(false)
                Text("今できる \(due.count)").tag(true)
            }.pickerStyle(.segmented)
            ScrollView {
                if matches.isEmpty {
                    VStack(spacing: 14) {
                        Text(all.isEmpty ? "保存したフレーズがここに並びます" :
                             dueOnly && due.isEmpty ? "今は復習の予定がありません" : "該当するフレーズはありません")
                            .font(.subheadline.bold()).multilineTextAlignment(.center)
                        if all.isEmpty {
                            Button("翻訳へ戻る") { model.changeTab(.home) }.buttonStyle(TrialButton())
                        } else {
                            Button("すべて表示") { query = ""; dueOnly = false }.buttonStyle(TrialButton())
                        }
                    }.padding(18).background(Color.panel, in: RoundedRectangle(cornerRadius: 20))
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(matches) { card in row(card, now: now) }
                    }
                }
            }.scrollDismissesKeyboard(.interactively)
        }
    }

    private func row(_ card: TrialCard, now: Date) -> some View {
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
                if card.due > now {
                    Text("次の復習　" + card.due.formatted(date: .abbreviated, time: .shortened))
                        .font(.footnote).foregroundStyle(Color.mist)
                }
                Button(card.due <= now ? "この一言を練習" : "予定を変えずに練習") { model.practiceOne(card.id) }
                    .buttonStyle(TrialButton())
                HStack(spacing: 24) {
                    Spacer()
                    Button { model.play(card.phrase.text) } label: { Label("再生", systemImage: "play.fill") }
                    Button("削除", role: .destructive) { deleting = card }.frame(minWidth: 44, minHeight: 44)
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
                if let deck = model.deck, !model.deckNeedsReload {
                    Text("累計 \(deck.studyDays.count) 日").font(.footnote).foregroundStyle(Color.mist)
                }
            }
            if let deck = model.deck, !model.deckNeedsReload {
                TimelineView(.periodic(from: Date(), by: 30)) { clock in
                    let now = max(Date(), clock.date)
                    let count = deck.scheduled(language: model.target.rawValue, now: now).count
                    if case .finished(let id, let finished) = model.study, TrialDeck.sameStudyDay(finished, now) {
                        summary(deck, now: now, completed: id, remaining: count)
                    } else if let card = model.practiceCard(at: now) {
                        if case .single = model.study {
                            HStack {
                                Text(model.extraPractice ? "自主練習・次の復習日は変わりません" : "選んだ1枚を練習中")
                                    .font(.footnote).foregroundStyle(Color.mist)
                                Spacer()
                                Button("一覧へ") {
                                    revealed = nil
                                    model.changeTab(.library)
                                }.font(.subheadline).frame(minHeight: 44)
                            }
                        } else {
                            Text("あと \(count) 枚").font(.footnote.bold()).foregroundStyle(Color.mist)
                        }
                        practice(card).id(card.id)
                    } else {
                        summary(deck, now: now, completed: nil, remaining: 0)
                    }
                }
            } else {
                TrialDeckStatus(model: model)
                Spacer()
            }
        }.padding(.horizontal, 12)
            .onChange(of: model.target.rawValue) { _, _ in revealed = nil }
            .onChange(of: model.deckNeedsReload) { _, failed in if failed { revealed = nil } }
    }

    private func summary(_ deck: TrialDeck, now: Date, completed: UUID?, remaining: Int) -> some View {
        let cards = deck.cards.filter { $0.phrase.language == model.target.rawValue }
        let next = cards.map(\.due).min()
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if completed != nil {
                    Label("練習できました", systemImage: "checkmark.circle.fill")
                        .font(.title3.bold()).foregroundStyle(Color.mint)
                } else {
                    Text(cards.isEmpty ? "まだカードはありません" : "今の復習は終わりました")
                        .font(.title3.bold())
                }
                if remaining > 0 {
                    Button("残り \(remaining) 枚に進む") { model.continuePractice() }.buttonStyle(TrialButton(primary: true))
                } else if let next {
                    Text("次の復習　" + next.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline).foregroundStyle(Color.mist)
                } else {
                    Text("翻訳画面の「ドリルに追加」から始めましょう。")
                        .font(.subheadline).foregroundStyle(Color.mist)
                }
                if !deck.studyDays.isEmpty {
                    weekCard(deck, now: now)
                }
                Button("翻訳へ戻る") { model.changeTab(.home) }.buttonStyle(TrialButton(primary: remaining == 0))
                if let completed {
                    Button("もう1回練習") {
                        revealed = nil
                        model.practiceOne(completed)
                    }.buttonStyle(TrialButton())
                } else if !cards.isEmpty {
                    Button("保存から一言選ぶ") { model.changeTab(.library) }.buttonStyle(TrialButton())
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.panel.opacity(0.76), in: RoundedRectangle(cornerRadius: 24))
        }
    }

    private func weekCard(_ deck: TrialDeck, now: Date) -> some View {
        let days = deck.week(at: now)
        let streak = deck.consecutiveDays(at: now)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("今週 \(days.filter { $0 }.count) 日").font(.headline)
                Spacer()
                if streak > 1 { Text("\(streak) 日連続").font(.footnote).foregroundStyle(Color.mint) }
            }
            HStack(spacing: 5) {
                ForEach(days.indices, id: \.self) { index in
                    let label = ["月", "火", "水", "木", "金", "土", "日"][index]
                    VStack(spacing: 6) {
                        Text(label)
                        Image(systemName: days[index] ? "checkmark" : "minus")
                    }.font(.footnote.bold()).frame(maxWidth: .infinity).padding(.vertical, 8)
                        .foregroundStyle(days[index] ? Color.mint : Color.mist)
                        .background(days[index] ? Color.mint.opacity(0.15) : Color.ink, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(label + (days[index] ? "曜日、学習済み" : "曜日、記録なし"))
                }
            }
            Text("全言語の学習日数・日本時間で1日1回集計").font(.caption).foregroundStyle(Color.mist)
        }.padding(14).background(Color.ink.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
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
            if revealed == card.id && model.extraPractice {
                Button("練習を終える") {
                    if model.finishExtra(card.id) { revealed = nil }
                }.buttonStyle(TrialButton(primary: true))
            } else if revealed == card.id {
                HStack {
                    ForEach(TrialCard.Grade.allCases, id: \.self) { grade in
                        Button {
                            if model.grade(card.id, grade) { revealed = nil }
                        } label: {
                            VStack(spacing: 3) {
                                Text(grade == .retry ? "もう一度" : grade == .good ? "言えた" : "すぐ言えた")
                                    .font(.subheadline.bold()).foregroundStyle(grade == .retry ? Color.pink : grade == .good ? Color.yellow : Color.mint)
                                Text(intervalLabel(card, grade)).font(.caption).foregroundStyle(Color.mist)
                            }.frame(maxWidth: .infinity, minHeight: 54)
                                .background(Color.panel, in: RoundedRectangle(cornerRadius: 14))
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func intervalLabel(_ card: TrialCard, _ grade: TrialCard.Grade) -> String {
        var preview = card
        preview.record(grade, now: Date())
        return grade == .retry ? "10分後" : String(format: "%.0f日後", preview.interval)
    }
}
