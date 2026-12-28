// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

/// A length of time in whole minutes, short for the eye and whole for the ear.
enum LengthOfTime {
    /// "2 h 5 min"
    static func short(_ seconds: Int) -> String {
        text(seconds, under: "<1 min") { "\($0) h" } minutes: { "\($0) min" }
    }

    /// "2 hours 5 minutes"
    static func spoken(_ seconds: Int) -> String {
        text(seconds, under: "less than a minute") { "\($0) hour" + ($0 == 1 ? "" : "s") }
            minutes: { "\($0) minute" + ($0 == 1 ? "" : "s") }
    }

    private static func text(_ seconds: Int, under: String, hours: (Int) -> String,
                             minutes: (Int) -> String) -> String {
        let (h, m) = (seconds / 3_600, seconds % 3_600 / 60)
        let parts = (h > 0 ? [hours(h)] : []) + (m > 0 ? [minutes(m)] : [])
        return parts.isEmpty ? under : parts.joined(separator: " ")
    }
}
