// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore

/// A length of time as a person types it and reads it.
enum HoldTime {
    /// Reads `90m`, `2h`, `1h30m` or `300s`. A bare number is refused: a guess at
    /// its unit would be off by sixty.
    static func seconds(_ text: String) throws(UsageProblem) -> Int {
        let problem = UsageProblem(words: "\"\(text)\" is no time to hold for. Write 90m, 2h or 1h30m, from 1m to 4h.")
        var rest = Substring(text), total = 0
        for (unit, length) in [("h", 3_600), ("m", 60), ("s", 1)] as [(Character, Int)] {
            let digits = rest.prefix { $0.isNumber }
            // Five digits are more than four hours in any unit, and more could overflow.
            guard !digits.isEmpty, digits.count <= 5, rest.dropFirst(digits.count).first == unit,
                  let number = Int(digits) else { continue }
            total += number * length
            rest = rest.dropFirst(digits.count + 1)
        }
        guard rest.isEmpty, LeaseRequest.seconds.contains(total) else { throw problem }
        return total
    }

    /// `1 h 20 min`, rounded up, so that nobody is told that nothing is left.
    static func text(_ seconds: Int) -> String {
        let minutes = (max(1, seconds) + 59) / 60
        let parts = [(minutes / 60, "h"), (minutes % 60, "min")].filter { $0.0 > 0 }
        return parts.map { "\($0.0) \($0.1)" }.joined(separator: " ")
    }
}
