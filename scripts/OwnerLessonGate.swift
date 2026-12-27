import Foundation

@MainActor
final class OwnerLessonGate {
    typealias Instant = ContinuousClock.Instant

    private struct Gesture {
        let token: UUID
        let page: URL
        let source: String
        let time: Instant
    }

    private struct Delivery {
        let gesture: Gesture
        let request: String
        let account: String
    }

    private enum Stage {
        case idle
        case tapped(Gesture)
        case translating(Delivery)
        case ready(Delivery, target: String, received: Instant)
    }

    private var stage: Stage = .idle

    func clear() {
        stage = .idle
    }

    func tap(page: URL, source: String, authorized: Bool, now: Instant = .now) -> UUID? {
        clear()
        guard authorized, page.scheme == "https", page.host != nil, page.user == nil, page.password == nil,
              page.port == nil, page.query == nil, page.fragment == nil,
              ["/", "/add", "/conversation"].contains(page.path), (1...500).contains(source.utf16.count)
        else { return nil }
        let gesture = Gesture(token: UUID(), page: page, source: source, time: now)
        stage = .tapped(gesture)
        return gesture.token
    }

    func bind(_ token: UUID?, request: String, account: String?, page: URL,
              source: String, now: Instant = .now) -> UUID? {
        guard case let .tapped(gesture) = stage, gesture.token == token else { return nil }
        clear()
        guard gesture.page == page, gesture.source == source, now >= gesture.time,
              now < gesture.time.advanced(by: .seconds(1)),
              let account, UUID(uuidString: account)?.uuidString.lowercased() == account,
              UUID(uuidString: request) != nil else { return nil }
        stage = .translating(Delivery(gesture: gesture, request: request, account: account))
        return token
    }

    func abandon(_ token: UUID?) {
        if case let .translating(job) = stage, job.gesture.token == token { clear() }
    }

    func complete(_ token: UUID?, result: [String: String], page: URL, now: Instant = .now) {
        guard case let .translating(job) = stage, job.gesture.token == token else { return }
        clear()
        guard job.gesture.page == page, now >= job.gesture.time,
              now < job.gesture.time.advanced(by: .seconds(30)),
              result["id"] == job.request, result["engine"] == "terra",
              result["direction"] == "ja-to-zh", let target = result["text"],
              (1...2000).contains(target.utf16.count) else { return }
        stage = .ready(job, target: target, received: now)
    }

    func consume(page: URL, account: String, body: String, now: Instant = .now) -> Bool {
        defer { clear() }
        guard case let .ready(job, target, received) = stage,
              now >= received, now < received.advanced(by: .seconds(3)),
              now < job.gesture.time.advanced(by: .seconds(30)),
              page == job.gesture.page, account == job.account,
              (1...24576).contains(body.utf8.count),
              let fields = try? JSONDecoder().decode([String: String].self, from: Data(body.utf8)),
              fields.count == 5, fields["direction"] == "ja-to-zh", fields["phraseId"]?.isEmpty == false,
              fields["pinyin"] != nil, fields["sourceText"] == job.gesture.source,
              fields["targetText"] == target else { return false }
        return true
    }
}
