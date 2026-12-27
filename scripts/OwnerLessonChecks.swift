import Foundation

@main
@MainActor
struct OwnerLessonChecks {
    static func main() throws {
        let origin = URL(string: "https://owner.invalid/")!
        let page = origin.appendingPathComponent("conversation")
        let other = origin.appendingPathComponent("library")
        let account = UUID().uuidString.lowercased()
        let request = UUID().uuidString.lowercased()
        let instant = ContinuousClock.Instant.now
        let response = ["id":request, "direction":"ja-to-zh", "engine":"terra", "text":"样本"]
        let explanation = ["phraseId":"trial-1", "direction":"ja-to-zh", "sourceText":"見本", "targetText":"样本", "pinyin":"yàng běn"]
        func body(_ fields: [String:String]) -> String {
            String(decoding: try! JSONEncoder().encode(fields), as: UTF8.self)
        }
        let original = body(explanation)
        let gate = OwnerLessonGate()
        @MainActor func begin() -> UUID {
            let token = gate.tap(page: page, source: "見本", authorized: true, now: instant)
            let job = gate.bind(token, request: request, account: account, page: page, source: "見本",
                                now: instant.advanced(by: .milliseconds(500)))
            precondition(job != nil)
            return job!
        }
        @MainActor func finish(_ seconds: Int = 14) {
            gate.complete(begin(), result: response, page: page, now: instant.advanced(by: .seconds(seconds)))
        }
        @MainActor func consume(_ seconds: Int, changed: [String:String]? = nil) -> Bool {
            gate.consume(page: page, account: account, body: changed.map(body) ?? original,
                         now: instant.advanced(by: .seconds(seconds)))
        }

        precondition(gate.tap(page: page, source: "見本", authorized: false, now: instant) == nil)
        precondition(gate.tap(page: other, source: "見本", authorized: true, now: instant) == nil)
        let late = gate.tap(page: page, source: "見本", authorized: true, now: instant)
        precondition(gate.bind(late, request: request, account: account, page: page, source: "見本",
                               now: instant.advanced(by: .seconds(1))) == nil)
        let missing = begin()
        precondition(!consume(2))
        gate.complete(missing, result: response, page: page, now: instant.advanced(by: .seconds(3)))
        precondition(!consume(4))
        finish()
        precondition(consume(15))
        precondition(!consume(15))
        finish()
        precondition(!consume(17))
        finish(29)
        precondition(!consume(30))
        finish(30)
        precondition(!consume(31))
        let interrupted = begin()
        gate.clear()
        gate.complete(interrupted, result: response, page: page, now: instant.advanced(by: .seconds(12)))
        precondition(!consume(13))
        let failed = begin()
        gate.abandon(failed)
        gate.complete(failed, result: response, page: page, now: instant.advanced(by: .seconds(12)))
        precondition(!consume(13))
        let old = begin()
        let current = begin()
        gate.complete(old, result: response, page: page, now: instant.advanced(by: .seconds(2)))
        gate.abandon(old)
        gate.complete(current, result: response, page: page, now: instant.advanced(by: .seconds(12)))
        gate.abandon(current)
        precondition(consume(13))
        for (name, value) in [("engine","device"),("direction","zh-to-ja"),("id",UUID().uuidString),("text","")] {
            var invalid = response
            invalid[name] = value
            gate.complete(begin(), result: invalid, page: page, now: instant.advanced(by: .seconds(14)))
            precondition(!consume(15))
        }
        for (name, value) in [("sourceText","別"),("targetText","不同"),("direction","ja-to-en"),("extra","value")] {
            finish()
            var invalid = explanation
            invalid[name] = value
            precondition(!consume(15, changed: invalid))
            precondition(!consume(15))
        }
        finish()
        precondition(!gate.consume(page: page, account: UUID().uuidString, body: original,
                                   now: instant.advanced(by: .seconds(15))))
        finish()
        precondition(!gate.consume(page: origin, account: account, body: original,
                                   now: instant.advanced(by: .seconds(15))))
        finish()
        gate.clear()
        precondition(!consume(15))
    }
}
