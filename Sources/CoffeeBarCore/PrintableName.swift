// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Text that comes from outside, cut to what a menu can show.
enum PrintableName {
    static let longest = 64

    /// One line: every run of white space becomes a space, and then the rules of
    /// `cut` apply.
    static func line(_ raw: String, longest: Int) -> String? {
        let spaced = String(String.UnicodeScalarView(raw.unicodeScalars.map {
            $0.properties.isWhitespace ? " " : $0
        }))
        guard let visible = cut(spaced, longest: .max) else { return nil }
        return cut(visible.split(separator: " ").joined(separator: " "), longest: longest)
    }

    /// No control or direction characters, no more than 64 in all, and `nil`
    /// when nothing is left.
    static func cut(_ raw: String) -> String? { cut(raw, longest: longest) }

    private static func cut(_ raw: String, longest: Int) -> String? {
        let visible = raw.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator,
                 .surrogate, .privateUse, .unassigned: return false
            default: return true
            }
        }
        let name = String(String.UnicodeScalarView(visible)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : String(name.prefix(longest))
    }
}
