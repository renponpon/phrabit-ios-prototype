import Foundation

struct TrialCard: Identifiable, Codable, Equatable {
    enum Grade: String, CaseIterable { case retry = "Bad", good = "Good", easy = "Perfect" }

    let id: UUID
    let phrase: TrialPhrase
    private(set) var due: Date
    private(set) var interval: Double = 0
    private(set) var ease: Double = 2.5
    private(set) var streak: Int = 0
    private(set) var maintenance: Bool = false

    init(phrase: TrialPhrase, now: Date) {
        id = UUID()
        self.phrase = phrase
        due = now
    }

    var stage: String {
        if maintenance { return interval >= 180 ? "定着" : "維持" }
        if interval == 0 { return "新規" }
        return interval < 3 ? "学習中" : "復習中"
    }

    func matches(_ query: String) -> Bool {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        if words.isEmpty || phrase.source.range(of: words, options: options) != nil ||
            phrase.text.range(of: words, options: options) != nil { return true }
        guard let reading = phrase.reading else { return false }
        let letters = words.filter { $0.isLetter }
        guard !letters.isEmpty, words.allSatisfy({ $0.isLetter || $0.isWhitespace || $0.isPunctuation }) else { return false }
        return reading.filter { $0.isLetter }.range(of: letters, options: options) != nil
    }

    mutating func record(_ grade: Grade, now: Date) {
        if grade == .retry {
            interval = 10.0 / 1440
            ease = max(1.3, ease - 0.2)
            streak = 0
            maintenance = false
        } else {
            let easy = grade == .easy
            streak += 1
            if maintenance {
                interval = [14.0, 45, 120].first { $0 > interval } ?? 180
            } else if streak >= 3 && easy {
                maintenance = true
                interval = 14
            } else if interval < 1 {
                interval = easy ? 3 : 1
            } else if interval == 1 {
                interval = easy ? 4 : 3
            } else {
                interval = (interval * ease * (easy ? 1.3 : 1)).rounded()
            }
            if easy { ease = min(3.5, ease + 0.15) }
        }
        due = now.addingTimeInterval(interval * 86400)
    }
}

struct TrialDeck: Codable, Equatable {
    private(set) var version = 1
    private(set) var cards: [TrialCard] = []
    private(set) var studyDays = Set<String>()

    private static let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .gmt
        value.firstWeekday = 2
        return value
    }()

    private static func dayKey(_ date: Date) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    func week(at date: Date) -> [Bool] {
        let calendar = Self.calendar
        guard let monday = calendar.dateInterval(of: .weekOfYear, for: date)?.start else { return [] }
        return (0..<7).map { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: monday) else { return false }
            return studyDays.contains(Self.dayKey(day))
        }
    }

    func consecutiveDays(at date: Date) -> Int {
        let calendar = Self.calendar
        var day = date
        var total = 0
        while total < studyDays.count && studyDays.contains(Self.dayKey(day)) {
            total += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return total
    }

    static func sameStudyDay(_ first: Date, _ second: Date) -> Bool {
        calendar.isDate(first, inSameDayAs: second)
    }

    func scheduled(language: String, now: Date) -> [TrialCard] {
        cards.filter { $0.phrase.language == language && $0.due <= now }
    }

    private var valid: Bool {
        version == 1 && cards.count <= 500 && Set(cards.map(\.id)).count == cards.count &&
        cards.allSatisfy { $0.phrase.isValid && $0.interval >= 0 && (1.3...3.5).contains($0.ease) &&
            $0.streak >= 0 && $0.streak < Int.max && $0.due.timeIntervalSinceReferenceDate.isFinite }
    }

    static func read(directory: URL, allowMissing: Bool = true) throws -> Self {
        let file = directory.appendingPathComponent("cards-v1.json")
        do {
            let data = try Data(contentsOf: file)
            let deck = try JSONDecoder().decode(Self.self, from: data)
            guard deck.valid else { throw TrialIssue.persistence }
            return deck
        } catch let error as CocoaError where allowMissing && error.code == .fileReadNoSuchFile {
            return Self()
        } catch {
            throw TrialIssue.persistence
        }
    }

    mutating func update(directory: URL, _ edit: (inout Self) throws -> Void) throws {
        var next = self
        try edit(&next)
        guard next.valid, try Self.read(directory: directory) == self else { throw TrialIssue.persistence }
        guard next != self else { return }
        do {
            let manager = FileManager.default
            var folder = directory
            try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            let data = try JSONEncoder().encode(next)
            let file = folder.appendingPathComponent("cards-v1.json")
            #if os(iOS)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: file, options: .atomic)
            #endif
            self = next
        } catch {
            throw TrialIssue.space
        }
    }

    mutating func add(_ phrase: TrialPhrase, now: Date) throws {
        guard phrase.isValid else { throw TrialIssue.response }
        if cards.contains(where: { $0.phrase.matches(phrase) }) { return }
        guard cards.count < 500 else { throw TrialIssue.limit }
        cards.insert(TrialCard(phrase: phrase, now: now), at: 0)
    }

    struct Removal {
        let card: TrialCard
        let index: Int
    }

    @discardableResult
    mutating func delete(_ id: UUID) -> Removal? {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return nil }
        return Removal(card: cards.remove(at: index), index: index)
    }

    mutating func restore(_ removal: Removal) throws {
        guard cards.count < 500 else { throw TrialIssue.limit }
        guard !cards.contains(where: { $0.id == removal.card.id || $0.phrase.matches(removal.card.phrase) }) else {
            throw TrialIssue.persistence
        }
        cards.insert(removal.card, at: min(removal.index, cards.count))
    }

    func next(language: String, now: Date) -> TrialCard? {
        scheduled(language: language, now: now).min { $0.due < $1.due }
    }

    mutating func practiceAgain(_ id: UUID, now: Date) {
        guard cards.contains(where: { $0.id == id }) else { return }
        studyDays.insert(Self.dayKey(now))
    }

    mutating func grade(_ id: UUID, _ grade: TrialCard.Grade, now: Date) {
        guard let index = cards.firstIndex(where: { $0.id == id && $0.due <= now }) else { return }
        cards[index].record(grade, now: now)
        studyDays.insert(Self.dayKey(now))
    }
}
