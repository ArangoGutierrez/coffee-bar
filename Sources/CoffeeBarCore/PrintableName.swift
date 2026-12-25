// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Names that come from outside, cut to what a menu can show.
enum PrintableName {
    static let longest = 64

    /// No control or direction characters, no more than 64 in all, and `nil`
    /// when nothing is left.
    static func cut(_ raw: String) -> String? {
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
