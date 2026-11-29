// Core lib/stationAnswers.ts; parsed answers, bounded to twice the preload.
import Foundation

struct StationAnswers<Answer> {
    private var answers: [Int?: (answer: Answer, asked: TimeInterval)] = [:]
    private var order: [Int?] = []

    static func measured(_ at: Int) -> Int { Int(floor(Double(at) / 600)) * 600 }

    static func timesToLoad(_ steps: [Int], shown: Int) -> [Int] {
        Array(Set(steps.map(measured)).sorted {
            abs($0 - shown) == abs($1 - shown) ? $0 > $1 : abs($0 - shown) < abs($1 - shown)
        }.prefix(37))
    }

    func get(_ at: Int?, now: TimeInterval) -> Answer? {
        guard let held = answers[at] else { return nil }
        let settled = at.map { held.asked - Double($0) >= 90 * 60 } ?? false
        return settled || now - held.asked < 300 ? held.answer : nil
    }

    mutating func put(_ at: Int?, answer: Answer, asked: TimeInterval) {
        order.removeAll { $0 == at }
        order.append(at)
        answers[at] = (answer, asked)
        while order.count > 74 { answers.removeValue(forKey: order.removeFirst()) }
    }
}
