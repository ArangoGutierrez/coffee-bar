// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Foundation
import Testing
@testable import CoffeeBarPower

private let socket = "/Users/person/Library/Application Support/coffee-bar/metrics.sock"

/// The places Claude Code reads settings from, in a folder of the test's own.
private struct Places {
    let root = FileManager.default.temporaryDirectory.appending(path: "cb-wiring-\(UUID().uuidString)")

    enum Place: String, CaseIterable {
        case managed = "managed/managed-settings.json"
        case dropIn = "managed/managed-settings.d/50-team.json"
        case device = "device.plist"
        case perUser = "user.plist"
        case remote = "remote-settings.json"
        case own = "settings.json"
        static let managing: [Place] = [.managed, .dropIn, .device, .perUser, .remote]
    }

    init() throws {
        try FileManager.default.createDirectory(
            at: root.appending(path: "managed/managed-settings.d"), withIntermediateDirectories: true)
    }

    func url(_ place: Place) -> URL { root.appending(path: place.rawValue) }

    var wiring: TapWiring {
        TapWiringReader(managedFolder: root.appending(path: "managed"),
                        managedPreferences: [url(.device), url(.perUser)],
                        remoteSettings: url(.remote), ownSettings: url(.own))
            .claudeWiring(socketPath: socket)
    }

    func write(_ settings: [String: Any], to place: Place) throws {
        let data = place.rawValue.hasSuffix(".plist")
            ? try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0)
            : try JSONSerialization.data(withJSONObject: settings)
        try data.write(to: url(place))
    }

    func write(_ text: String, to place: Place) throws { try Data(text.utf8).write(to: url(place)) }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private func block(_ changes: [String: String?] = [:]) throws -> [String: Any] {
    let text = TapSnippet.claudeCode(socketPath: socket)
    var settings = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    var env = try #require(settings["env"] as? [String: String])
    for (name, value) in changes { env[name] = value }
    settings["env"] = env
    return settings
}

@Test func thePastedLinesAreWired() throws {
    let places = try Places()
    defer { places.remove() }
    #expect(places.wiring == .notWired)
    try places.write(["model": "opus", "env": ["DISABLE_FEEDBACK_COMMAND": "1"]], to: .own)
    #expect(places.wiring == .notWired)
    try places.write(TapSnippet.claudeCode(socketPath: socket), to: .own)
    #expect(places.wiring == .wired)
    // Something of the user's beside them changes nothing.
    try places.write(try block(["OTEL_METRIC_EXPORT_INTERVAL": "30000", "FOO": "1"]), to: .own)
    #expect(places.wiring == .wired)
}

@Test func linesThatWereCutAreNamed() throws {
    let places = try Places()
    defer { places.remove() }
    try places.write(try block(["OTEL_EXPORTER_OTLP_METRICS_PROTOCOL": nil,
                                "OTEL_METRICS_EXPORTER": "console"]), to: .own)
    #expect(places.wiring == .incomplete(["OTEL_EXPORTER_OTLP_METRICS_PROTOCOL", "OTEL_METRICS_EXPORTER"]))
}

@Test func metricsThatGoSomewhereElseAreLeftAlone() throws {
    let places = try Places()
    defer { places.remove() }
    // Named bug this catches: asking somebody with a collector of their own to
    // paste lines that would take it away.
    try places.write(["env": ["OTEL_EXPORTER_OTLP_ENDPOINT": "http://localhost:4318",
                              "CLAUDE_CODE_ENABLE_TELEMETRY": "1", "FOO": "1"]], to: .own)
    #expect(places.wiring == .foreign(["CLAUDE_CODE_ENABLE_TELEMETRY", "OTEL_EXPORTER_OTLP_ENDPOINT"]))
    // The socket of another copy of this app is somewhere else too.
    try places.write(try block(["OTEL_EXPORTER_OTLP_METRICS_ENDPOINT": "unix:///tmp/metrics.sock"]), to: .own)
    guard case .foreign(let names) = places.wiring else {
        Issue.record("\(places.wiring)")
        return
    }
    #expect(names.count == 10)
}

@Test func anOrganisationThatSetsTelemetryDecides() throws {
    let settings: [([String: Any], [String])] = [
        (["env": ["OTEL_EXPORTER_OTLP_ENDPOINT": "http://collector.example:4318"]], ["OTEL_EXPORTER_OTLP_ENDPOINT"]),
        (["env": ["CLAUDE_CODE_ENABLE_TELEMETRY": "0", "FOO": "1"]], ["CLAUDE_CODE_ENABLE_TELEMETRY"]),
        (["otelHeadersHelper": "/usr/local/bin/headers"], ["otelHeadersHelper"]),
    ]
    for place in Places.Place.managing {
        for (value, names) in settings {
            let places = try Places()
            defer { places.remove() }
            // Even with the lines pasted: a managed value wins over them.
            try places.write(try block(), to: .own)
            try places.write(value, to: place)
            #expect(places.wiring == .managed(names), "\(place) \(names)")
        }
    }
}

@Test func anOrganisationThatSaysNothingAboutTelemetryDoesNotDecide() throws {
    let places = try Places()
    defer { places.remove() }
    try places.write(try block(), to: .own)
    for place in Places.Place.managing {
        try places.write(["model": "opus", "env": ["DISABLE_FEEDBACK_COMMAND": "1"]], to: place)
    }
    #expect(places.wiring == .wired)
    // Not a settings file, and Claude Code does not read it either.
    try Data("OTEL_".utf8).write(to: places.root.appending(path: "managed/managed-settings.d/README.txt"))
    #expect(places.wiring == .wired)
}

@Test func managedSettingsThatCannotBeReadAreNotGuessedAt() throws {
    for place in Places.Place.managing {
        for text in ["{ \"env\": ", "[]", ""] {
            let places = try Places()
            defer { places.remove() }
            try places.write(try block(), to: .own)
            try places.write(text, to: place)
            #expect(places.wiring == .unreadable(places.url(place).lastPathComponent), "\(place) \(text)")
        }
    }
    // It names a program that makes the settings, and what that says is unknown.
    let places = try Places()
    defer { places.remove() }
    try places.write(["policyHelper": ["path": "/usr/local/bin/policy"]], to: .managed)
    #expect(places.wiring == .unreadable("managed-settings.json"))

    // Closed to this user.
    try places.write([:], to: .managed)
    #expect(places.wiring == .notWired)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: places.url(.managed).path)
    #expect(places.wiring == .unreadable("managed-settings.json"))
}

@Test func theUsersOwnFileThatCannotBeReadIsNamed() throws {
    let places = try Places()
    defer { places.remove() }
    try places.write("{ \"env\": {", to: .own)
    #expect(places.wiring == .unreadable("settings.json"))
}

@Test func theLiveReaderLooksWhereClaudeCodeLooks() {
    // Read out of Claude Code 2.1.358 itself.
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    #expect(TapWiringReader.livePaths == [
        "/Library/Application Support/ClaudeCode/managed-settings.json",
        "/Library/Application Support/ClaudeCode/managed-settings.d",
        "/Library/Managed Preferences/com.anthropic.claudecode.plist",
        "/Library/Managed Preferences/\(NSUserName())/com.anthropic.claudecode.plist",
        home + "/.claude/remote-settings.json",
        home + "/.claude/settings.json",
    ])
}
