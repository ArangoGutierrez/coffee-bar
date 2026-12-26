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

    // Packed messages would be refused, and the user would see no reason.
    try places.write(try block(["OTEL_EXPORTER_OTLP_METRICS_COMPRESSION": "gzip"]), to: .own)
    #expect(places.wiring == .incomplete(["OTEL_EXPORTER_OTLP_METRICS_COMPRESSION"]))
}

@Test func ourOwnLinesWithAWrongPathAreNotSomebodyElses() throws {
    // Named bug this catches: "Claude Code sends telemetry to somewhere else",
    // said to somebody who left the placeholder of the documents in the path.
    let places = try Places()
    defer { places.remove() }
    let endpoint = "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT"
    for path in ["unix:///Users/YOU/Library/Application Support/coffee-bar/metrics.sock",
                 "unix:///Users/person/Library/Application%20Support/coffee-bar/metrics.sock"] {
        try places.write(try block([endpoint: path]), to: .own)
        #expect(places.wiring == .incomplete([endpoint]), "\(path)")
    }
    try places.write(try block([endpoint: nil]), to: .own)
    #expect(places.wiring == .incomplete([endpoint]))
}

@Test func namesThatSendNothingAnywhereAreNobodysTelemetry() throws {
    let places = try Places()
    defer { places.remove() }
    let quiet: [[String: Any]] = [
        ["env": ["CLAUDE_CODE_ENABLE_TELEMETRY": "0"]],
        ["env": ["CLAUDE_CODE_ENABLE_TELEMETRY": "false", "OTEL_METRICS_EXPORTER": "otlp",
                 "OTEL_EXPORTER_OTLP_ENDPOINT": "http://localhost:4318"]],
        ["env": ["CLAUDE_CODE_ENABLE_TELEMETRY": "1", "OTEL_METRICS_EXPORTER": "none"]],
        ["env": ["OTEL_METRIC_EXPORT_INTERVAL": "30000"]],
        ["otelHeadersHelper": "/usr/local/bin/headers"],
    ]
    for settings in quiet {
        try places.write(settings, to: .own)
        #expect(places.wiring == .notWired, "\(settings)")
    }
    // The printed lines turn logs off, so somebody who sends logs is asked
    // nothing. Without the first name it may be on in the shell.
    for exporter in ["OTEL_METRICS_EXPORTER", "OTEL_LOGS_EXPORTER", "OTEL_TRACES_EXPORTER"] {
        try places.write(["env": [exporter: "otlp"]], to: .own)
        #expect(places.wiring == .foreign([exporter]))
    }
}

@Test func metricsThatGoSomewhereElseAreLeftAlone() throws {
    let places = try Places()
    defer { places.remove() }
    // Named bug this catches: asking somebody with a collector of their own to
    // paste lines that would take it away.
    try places.write(["env": ["OTEL_EXPORTER_OTLP_ENDPOINT": "http://localhost:4318",
                              "CLAUDE_CODE_ENABLE_TELEMETRY": "1", "FOO": "1"]], to: .own)
    #expect(places.wiring == .foreign(["CLAUDE_CODE_ENABLE_TELEMETRY", "OTEL_EXPORTER_OTLP_ENDPOINT"]))
    // Neither a socket nor the name of ours is a sign that it is this app's.
    for endpoint in ["unix:///tmp/metrics.sock", "https://example.com/coffee-bar/metrics.sock"] {
        try places.write(try block(["OTEL_EXPORTER_OTLP_METRICS_ENDPOINT": endpoint]), to: .own)
        guard case .foreign(let names) = places.wiring else {
            Issue.record("\(endpoint): \(places.wiring)")
            continue
        }
        #expect(names.count == 11)
    }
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

@Test func aMacWithoutManagedSettingsIsTheUsualOne() throws {
    // Named bug this catches: "managed-settings.d could not be read" on every
    // Mac that no organisation manages, where the folder does not exist.
    let places = try Places()
    defer { places.remove() }
    let managed = places.url(.managed).deletingLastPathComponent()
    let dropIns = places.url(.dropIn).deletingLastPathComponent()
    for folder in [dropIns, managed] {
        try? FileManager.default.removeItem(at: places.url(.own))
        try FileManager.default.removeItem(at: folder)
        #expect(places.wiring == .notWired)
        try places.write(block(), to: .own)
        #expect(places.wiring == .wired)
    }
    // One that is there and says nothing could hide a decision.
    try FileManager.default.createDirectory(at: dropIns, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: dropIns.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dropIns.path) }
    #expect(places.wiring == .unreadable("managed-settings.d"))
}

@Test func theUsersOwnFileThatCannotBeReadIsAnotherMatter() throws {
    // It decides nothing for anybody, and its owner may be editing it.
    let places = try Places()
    defer { places.remove() }
    try places.write("{ \"env\": {", to: .own)
    #expect(places.wiring == .ownUnreadable)
    try places.write("[]", to: .managed)
    #expect(places.wiring == .unreadable("managed-settings.json"))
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
