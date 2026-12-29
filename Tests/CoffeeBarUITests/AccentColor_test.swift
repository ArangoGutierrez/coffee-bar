// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import SwiftUI
import Testing
@testable import CoffeeBarUI

// macOS draws the selected page, the switches, the sliders and the focus rings in the accent
// colour of the app. An app that brings none gets the blue of the system, and no view can
// change that for the selection of a sidebar. So the colour is a file in the bundle.

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private struct Entry: Decodable {
    let name: String?, appearance: String?, colour: [Double]?

    enum CodingKeys: String, CodingKey {
        case name = "Name", appearance = "Appearance", colour = "Color components"
    }
}

/// What macOS itself reads out of the compiled catalog. The tool belongs to macOS and not to Xcode.
private func accents() throws -> [String: [Double]] {
    let tool = Process(), output = Pipe()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/assetutil")
    tool.arguments = ["--info", packageRoot.appending(path: "assets/art/accent/Assets.car").path]
    tool.standardOutput = output
    tool.standardError = FileHandle.nullDevice
    try tool.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    tool.waitUntilExit()
    let entries = try JSONDecoder().decode([Entry].self, from: data).filter { $0.name == "AccentColor" }
    return Dictionary(entries.map { ($0.appearance ?? "NSAppearanceNameSystem", $0.colour ?? []) },
                      uniquingKeysWith: { first, _ in first })
}

@Test func theAccentOfTheAppIsTheColourOfItsPalette() throws {
    // Named bug this catches: the settings window in the blue of the system beside a panel in
    // the colour of coffee, or the two in two browns after one of them was changed.
    let found = try accents()
    let expected: [(String, ColorScheme, ColorSchemeContrast)] = [
        ("NSAppearanceNameSystem", .light, .standard),
        ("NSAppearanceNameDarkAqua", .dark, .standard),
        ("NSAppearanceNameAccessibilitySystem", .light, .increased),
        ("NSAppearanceNameAccessibilityDarkAqua", .dark, .increased),
    ]
    #expect(Set(found.keys) == Set(expected.map(\.0)))
    for (name, scheme, contrast) in expected {
        let colour = try #require(found[name], "no accent for \(name)")
        let palette = try #require(BrandPalette.rgb(.state, scheme: scheme, contrast: contrast))
        try #require(colour.count == 4)
        // The file has whole steps of 1/255.
        for (value, wanted) in zip(colour, [palette.r, palette.g, palette.b, 1]) {
            #expect(abs(value - wanted) <= 0.51 / 255, "\(name): \(colour) is not \(palette)")
        }
    }
}

@Test func theBuildPutsTheAccentIntoTheBundleAndNamesIt() throws {
    // Named bug this catches: the file without the key, or the key without the file. macOS
    // says nothing about either, and draws in blue.
    let code = try String(contentsOf: packageRoot.appending(path: "scripts/build-app.sh"), encoding: .utf8)
        .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.hasPrefix("#") }.joined(separator: "\n")
    #expect(code.contains(#"command cp -f "${REPO_ROOT}/assets/art/accent/Assets.car" "${CONTENTS}/Resources/Assets.car""#))
    #expect(code.contains("<key>NSAccentColorName</key>\n<string>AccentColor</string>"))
    #expect(code.contains("plutil -extract NSAccentColorName raw -o -"), "and reads the key back")
}

@Test func theCompiledAccentNamesNobody() throws {
    // Named bug this catches: a tool that writes the folder it ran in into the file, and with
    // it the name of whoever ran it. The scan of tracked files reads only text.
    let file = try Data(contentsOf: packageRoot.appending(path: "assets/art/accent/Assets.car"))
    let text = try #require(String(data: file, encoding: .isoLatin1))
    #expect(text.contains("AccentColor"))
    for folder in ["/Users/", "/home/", "/private/", "/var/folders/"] {
        #expect(text.contains(folder) == false, "the file has a path with \(folder)")
    }
}
