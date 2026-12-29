// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarCore

/// The fixture directory, resolved from `#filePath`.
///
/// Never from the working directory: under `swift test` the working directory
/// is not the package root, and a fixture test that silently reads nothing is
/// worse than no test at all.
private var fixtures: URL {
    URL(fileURLWithPath: #filePath)     // …/Tests/CoffeeBarCoreTests/HookEvent_test.swift
        .deletingLastPathComponent()    // …/Tests/CoffeeBarCoreTests
        .deletingLastPathComponent()    // …/Tests
        .appending(path: "Fixtures/claude-hooks")
}

private func fixtureNames() throws -> [String] {
    try FileManager.default
        .contentsOfDirectory(atPath: fixtures.path)
        .filter { $0.hasSuffix(".json") }
        .sorted()
}

private func fixtureData(_ name: String) throws -> Data {
    try Data(contentsOf: fixtures.appending(path: name))
}

private func decode(_ name: String) throws -> HookEvent {
    try JSONDecoder().decode(HookEvent.self, from: fixtureData(name))
}

/// The payload as a raw dictionary, read by a decoder that is NOT `Codable`.
///
/// Every cross-check below compares the decoded property against this, so the
/// expectation is derived independently of the `CodingKeys` map under test.
private func rawPayload(_ name: String) throws -> [String: Any] {
    let object = try JSONSerialization.jsonObject(with: try fixtureData(name))
    return try #require(object as? [String: Any])
}

@Test func everyCapturedPayloadDecodes() throws {
    // Named bug this catches: a CodingKeys map that does not match what Claude
    // Code actually sends. Design §9 is the reason this test reads recorded
    // bytes, so a renamed or missing key fails here rather than in the field
    // with an ingest that silently drops every event.
    let names = try fixtureNames()
    #expect(names.count >= 4,
            "found \(names.count) fixtures at \(fixtures.path); the corpus is missing events")

    for name in names {
        let event = try decode(name)
        let raw = try rawPayload(name)
        // Compared against `JSONSerialization`, not against another `Codable`
        // read of the same keys: a wrong CodingKey moves the value, and only an
        // independent reader of the wire name catches that.
        #expect(event.sessionID == raw["session_id"] as? String,
                "\(name): sessionID did not come from session_id")
        #expect(event.hookEventName == raw["hook_event_name"] as? String,
                "\(name): hookEventName did not come from hook_event_name")
        #expect(event.cwd == raw["cwd"] as? String, "\(name): cwd mismatch")
        #expect(!event.sessionID.isEmpty)
        #expect(!event.hookEventName.isEmpty)
    }
}

@Test func theCorpusCoversEveryEventTheHubActsOn() throws {
    // A corpus that lost an event would let Task 3 write a transition against
    // nothing.
    //
    // `SessionStart` and `SessionEnd` are NOT required: they need a session
    // boundary and the 2026-07-28 capture did not produce one. Design §3.2
    // records that nothing observed reports session end. Do not add them here
    // until a real payload lands in the corpus — a required name with no
    // fixture behind it is the M0 failure mode.
    let names = try Set(fixtureNames().map { try decode($0).hookEventName })
    for required in ["PreToolUse", "PostToolUse", "PermissionDenied", "Stop"] {
        #expect(names.contains(required), "no fixture for \(required)")
    }
}

@Test func preToolUseCarriesItsToolName() throws {
    let event = try decode("pre-tool-use.json")
    #expect(event.kind == .preToolUse)
    #expect(event.toolName == "Bash")
}

@Test func aToolEventCarriesTheIDOfItsCall() throws {
    // The id is the only thing that pairs the end of a call with its start when
    // several calls run at once.
    for name in ["pre-tool-use.json", "post-tool-use.json", "post-tool-use-failure.json",
                 "permission-denied.json"] {
        let id = try #require(try rawPayload(name)["tool_use_id"] as? String, "\(name)")
        #expect(try decode(name).toolUseID == id, "\(name)")
    }
    #expect(try decode("stop.json").toolUseID == nil)
}

@Test func theTwoPromptsAreToldApart() throws {
    #expect(try decode("notification-permission-prompt.json").kind == .notification)
    #expect(try decode("notification-permission-prompt.json").notification == .permissionPrompt)
    #expect(try decode("notification-idle-prompt.json").notification == .idlePrompt)
    #expect(try decode("stop.json").notification == nil)
}

@Test func anotherNotificationTypeDecodesAsNone() throws {
    for value in [#""auth_success""#, "7", "null"] {
        let raw = Data(#"{"hook_event_name":"Notification","session_id":"s","notification_type":\#(value)}"#.utf8)
        #expect(try JSONDecoder().decode(HookEvent.self, from: raw).notification == nil, "\(value)")
    }
}

private func runningTasks(_ json: String) throws -> Int {
    let raw = Data(#"{"hook_event_name":"Stop","session_id":"s","background_tasks":\#(json)}"#.utf8)
    return try JSONDecoder().decode(HookEvent.self, from: raw).runningBackgroundTasks
}

@Test func theEndOfATurnCountsTheTasksStillRunning() throws {
    #expect(try decode("stop-background-task.json").runningBackgroundTasks == 1)
    #expect(try decode("stop.json").runningBackgroundTasks == 0)
    #expect(try decode("pre-tool-use.json").runningBackgroundTasks == 0)
    #expect(try runningTasks(#"[{"type":"shell","status":"running"},{"type":"subagent","status":"running"}]"#) == 2)
}

@Test func aTaskThatNeedsThisMacForNothingDoesNotCount() throws {
    // The first runs on another machine. The second waits for something.
    #expect(try runningTasks(#"[{"type":"cloud session","status":"running"}]"#) == 0)
    #expect(try runningTasks(#"[{"type":"monitor","status":"running"}]"#) == 0)
    for status in ["completed", "failed", "killed"] {
        #expect(try runningTasks(#"[{"type":"shell","status":"\#(status)"}]"#) == 0, "\(status)")
    }
    // A task of a kind this build has never seen is work until shown otherwise.
    #expect(try runningTasks(#"[{"type":"something new","status":"running"}]"#) == 1)
}

@Test func theEndOfATurnSaysWhetherAnAgentGoesOn() throws {
    func runsSubagent(_ type: String, _ status: String = "running") throws -> Bool {
        let raw = Data(#"""
        {"hook_event_name":"Stop","session_id":"s","background_tasks":
         [{"type":"shell","status":"running"},{"type":"\#(type)","status":"\#(status)"}]}
        """#.utf8)
        return try JSONDecoder().decode(HookEvent.self, from: raw).runsSubagent
    }
    for type in ["subagent", "teammate", "workflow"] {
        #expect(try runsSubagent(type), "\(type)")
        #expect(try !runsSubagent(type, "completed"), "\(type)")
    }
    for type in ["shell", "monitor", "MCP task", "cloud session"] {
        #expect(try !runsSubagent(type), "\(type)")
    }
}

@Test func aTaskListOfAnotherShapeCostsOnlyTheCount() throws {
    // Named bug this catches: one changed field in a payload that ends a turn
    // failing the whole payload, so the turn never ends.
    for shape in ["3", "null", #""none""#, "{}", "[]", "[1]", #"[{"status":7}]"#] {
        #expect(try runningTasks(shape) == 0, "\(shape)")
    }
    // One odd entry does not hide the one beside it.
    #expect(try runningTasks(#"[1,{"type":"shell","status":"running"}]"#) == 1)
}

@Test func onlyAStartAndAnInterruptCarryASource() throws {
    // This replaces `aCapturedPayloadCarriesNoSourceBecauseSessionStartWasNotCaptured`,
    // whose comment predicted exactly this: "if a SessionStart fixture lands,
    // this test goes red and whoever adds it must assert source for real." One
    // did — captured by running `claude -p` headless, which crosses a real
    // session boundary — so here is the real assertion.
    //
    // Named bug this catches: `source` decoded from the wrong key, or applied
    // to every event. `Interrupt` uses the same key for who interrupted, and
    // nothing reads that value.
    #expect(try decode("session-start.json").source == "startup")
    #expect(try decode("session-start-compact.json").source == "compact")

    #expect(try decode("interrupt.json").source == "user")

    #expect(try decode("session-start-clear.json").source == "clear")
    #expect(try decode("session-start-resume.json").source == "resume")

    let carriers = ["session-start.json", "session-start-compact.json", "session-start-clear.json",
                    "session-start-resume.json", "interrupt.json"]
    for name in try fixtureNames() where !carriers.contains(name) {
        #expect(try decode(name).source == nil, "\(name) carries `source`; only SessionStart should")
    }
}

@Test func onlyTheTwoHalvesOfAChangeOfSessionSaySo() throws {
    let expected: [String: SessionSwitch] = [
        "session-end-clear.json": .clear, "session-start-clear.json": .clear,
        "session-end-resume.json": .resume, "session-start-resume.json": .resume]
    for name in try fixtureNames() {
        #expect(try decode(name).sessionSwitch == expected[name], "\(name)")
    }
    // The same key holds prose on another event, and one of the words there
    // means nothing.
    for (event, key) in [("PermissionDenied", "reason"), ("Interrupt", "source"),
                         ("SessionStart", "reason"), ("SessionEnd", "source")] {
        let raw = Data(#"{"hook_event_name":"\#(event)","session_id":"s","\#(key)":"clear"}"#.utf8)
        #expect(try JSONDecoder().decode(HookEvent.self, from: raw).sessionSwitch == nil, "\(event)")
    }
}

@Test func aFieldThatChangesItsTypeCostsOnlyItself() throws {
    // Named bug this catches: `Stop` dropped because an agent release turned one
    // string into an object, so the turn never ends.
    let raw = Data(#"{"hook_event_name":"Stop","session_id":"s","cwd":7,"source":{"kind":"clear"},"tool_name":["Bash"],"tool_use_id":4,"notification_type":{},"reason":1}"#.utf8)
    let event = try JSONDecoder().decode(HookEvent.self, from: raw)
    #expect(event == HookEvent(hookEventName: "Stop", sessionID: "s"))
}

@Test func aCallIDOfAnyLengthIsNotKept() throws {
    // The body of one event may be a mebibyte, and an open call is remembered.
    func ids(_ length: Int) throws -> [String?] {
        let id = String(repeating: "a", count: length)
        let raw = Data(#"{"hook_event_name":"PreToolUse","session_id":"s","tool_use_id":"\#(id)","agent_id":"\#(id)"}"#.utf8)
        let event = try JSONDecoder().decode(HookEvent.self, from: raw)
        return [event.toolUseID, event.agentID]
    }
    #expect(try ids(256).map { $0?.count } == [256, 256])
    #expect(try ids(257) == [nil, nil])
}

@Test func anEventInsideASubagentNamesIt() throws {
    // As the hook reference of Claude Code has it: the field is there in a subagent only.
    func agent(_ more: String) throws -> String? {
        let raw = Data(#"{"hook_event_name":"PreToolUse","session_id":"s","tool_use_id":"t"\#(more)}"#.utf8)
        return try JSONDecoder().decode(HookEvent.self, from: raw).agentID
    }
    #expect(try agent(#","agent_id":"agent-abc123","agent_type":"Explore""#) == "agent-abc123")
    #expect(try agent("") == nil)
    #expect(try agent(#","agent_id":7"#) == nil)
}

@Test func sessionStartCarriesASmallerFieldSetThanAToolEvent() throws {
    // Measured, not assumed: SessionStart carries neither agent_type,
    // permission_mode nor effort, while PreToolUse carries all three. A decoder
    // that made those non-optional would decode PreToolUse and throw on
    // SessionStart — and a corpus of only tool events would never reveal it.
    let start = try rawPayload("session-start.json")
    for absent in ["agent_type", "permission_mode", "effort"] {
        #expect(start[absent] == nil, "SessionStart grew \(absent); the decoder's optionality assumption changed")
    }
    let tool = try rawPayload("pre-tool-use.json")
    for present in ["agent_type", "permission_mode", "effort"] {
        #expect(tool[present] != nil, "PreToolUse lost \(present); this test no longer discriminates")
    }
}

@Test func anUnknownEventDecodesWithNoKind() throws {
    // Claude Code adds hook events over time. An unknown one must decode and
    // classify as nil, so the hub can ignore it. Named bug this catches: a
    // `HookEventKind` decoded directly, which makes the whole payload fail to
    // decode and takes the KNOWN events on that connection down with it.
    let raw = Data("""
        {"hook_event_name":"SomeFutureEvent","session_id":"s1"}
        """.utf8)
    let event = try JSONDecoder().decode(HookEvent.self, from: raw)
    #expect(event.hookEventName == "SomeFutureEvent")
    #expect(event.kind == nil)
}

@Test func aPayloadWithNoSessionIDFailsToDecode() throws {
    // `session_id` is the key everything is keyed by. A payload without one is
    // not a session event, and accepting it with an empty id would merge every
    // such payload into one phantom session that holds the machine awake.
    let raw = Data(#"{"hook_event_name":"Stop"}"#.utf8)
    #expect(throws: (any Error).self) {
        try JSONDecoder().decode(HookEvent.self, from: raw)
    }
}

@Test func aNameThatIsFarTooLongIsNotKept() throws {
    // Named bug this catches: both were kept as they came, for every session of
    // the life of the app, and a body may have 1 MiB.
    func event(session: String, folder: String) throws -> HookEvent {
        let body = ["hook_event_name": "Stop", "session_id": session, "cwd": folder]
        return try JSONDecoder().decode(HookEvent.self, from: JSONEncoder().encode(body))
    }
    let longest = String(repeating: "s", count: HookEvent.longestSessionID)
    #expect(try event(session: longest, folder: "/src").sessionID == longest)
    #expect(throws: DecodingError.self) { try event(session: longest + "s", folder: "/src") }
    // All sessions without a name would be one, and the end of one would end the others.
    #expect(throws: DecodingError.self) { try event(session: "", folder: "/src") }

    // The folder is only shown, so a turn still ends without it.
    let deep = "/" + String(repeating: "d", count: Int(PATH_MAX) - 1)
    #expect(try event(session: "s", folder: deep).cwd == deep)
    #expect(try event(session: "s", folder: deep + "d").cwd == nil)
}
