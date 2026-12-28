// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import CoffeeBarCore
@testable import CoffeeBarClient

/// An app that says what it is told to, and remembers what it was asked.
private final class App: ControlSending, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [ControlRequest] = []
    private let answer: ControlOutcome
    private let state: StatusOutcome

    init(_ answer: ControlOutcome = .answered(.released), status: StatusOutcome = .nothing(.notRunning)) {
        self.answer = answer
        state = status
    }

    var asked: [ControlRequest] { lock.withLock { kept } }
    func send(_ request: ControlRequest) -> ControlOutcome { lock.withLock { kept.append(request) }; return answer }
    func status() -> StatusOutcome { state }
}

private func started(_ app: App = App()) -> MCPServer {
    MCPServer(version: "9.8.7", control: app, pid: 41, newID: { "made-up" })
}

/// What an agent sent, line by line, recorded on 25 December 2026.
private func recording(_ name: String) throws -> [String] {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/mcp/\(name).jsonl")
    return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
}

private typealias Object = [String: Any]

private func object(_ answer: Data?) throws -> Object {
    let data = try #require(answer)
    #expect(!data.contains(UInt8(ascii: "\n")))
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? Object)
    #expect(object["jsonrpc"] as? String == "2.0")
    return object
}

private func result(_ answer: Data?) throws -> Object {
    let object = try object(answer)
    #expect(object["error"] == nil)
    return try #require(object["result"] as? Object)
}

private func said(_ result: Object) throws -> String {
    let content = try #require(result["content"] as? [Object])
    #expect(content.count == 1 && content[0]["type"] as? String == "text")
    return try #require(content[0]["text"] as? String)
}

private let modern = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","#
    + #""io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"n","title":"Codex"}}"#

private func call(_ tool: String, _ arguments: String, meta: String = modern) -> Data {
    Data(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments),\#(meta)}}"#.utf8)
}

private let state = IngestStatus(
    version: "t", intent: .auto, standing: .auto, holding: true, because: .sessions, working: 1, attention: 0, waiting: 0, done: 0,
    power: .init(source: .ac, charge: 80, floor: 15), memoryPressure: .normal,
    heavyWork: HeavyWork(memory: .normal, loadPerCore: 0.5, heat: .nominal), lidCausesSleep: true, sleepDisabled: false,
    leases: [], requestsPausedFor: nil, refuses: nil, appsToQuit: nil, hookHealth: .wired, hooks: [:], listening: true)

// MARK: - The recordings

@Test func claudeCodeIsAnsweredInTheRevisionOf2026() throws {
    var server = started(App(status: .answered(state, json: Data())))
    let lines = try recording("claude-2026")
    try #require(lines.count == 3)

    let first = try object(server.answer(Data(lines[0].utf8)))
    #expect(first["id"] as? String == "server-discover-probe-1")
    let found = try #require(first["result"] as? Object)
    #expect(Set(found.keys) == ["resultType", "_meta", "supportedVersions", "capabilities", "instructions", "ttlMs",
                                "cacheScope"])
    #expect(found["supportedVersions"] as? [String] == ["2026-07-28"])
    #expect((found["capabilities"] as? Object)?.keys.sorted() == ["tools"])
    let info = (found["_meta"] as? Object)?["io.modelcontextprotocol/serverInfo"] as? Object
    #expect(info?["name"] as? String == "coffee-bar" && info?["version"] as? String == "9.8.7")

    let second = try object(server.answer(Data(lines[1].utf8)))
    #expect(second["id"] as? Int == 0)
    let listed = try #require(second["result"] as? Object)
    #expect(Set(listed.keys) == ["resultType", "tools", "ttlMs", "cacheScope"])
    #expect((listed["tools"] as? [Object])?.map { $0["name"] as? String }
            == ["keep_awake", "release", "power_status"])

    let answered = try result(server.answer(Data(lines[2].utf8)))
    #expect(Set(answered.keys) == ["resultType", "content", "isError"])
    #expect(answered["isError"] as? Bool == false)
    #expect(try said(answered).hasPrefix("The Mac is held awake: an agent is working.\n"))
    for result in [found, listed, answered] { #expect(result["resultType"] as? String == "complete") }
    for result in [found, listed] {
        #expect((result["ttlMs"] as? Int).map { $0 > 0 } == true && result["cacheScope"] as? String == "private")
    }
}

@Test func claudeCodeIsAnsweredInTheRevisionOf2025() throws {
    var server = started(App(status: .answered(state, json: Data())))
    // It asked a server that knows no `server/discover` first.
    let lines = try recording("claude-2025").dropFirst().map { Data($0.utf8) }
    try #require(lines.count == 4)

    let hello = try result(server.answer(lines[0]))
    #expect(Set(hello.keys) == ["protocolVersion", "capabilities", "serverInfo", "instructions"])
    #expect(hello["protocolVersion"] as? String == "2025-11-25")
    #expect((hello["serverInfo"] as? Object)?["name"] as? String == "coffee-bar")
    #expect(server.answer(lines[1]) == nil, "a notification is not answered")
    let listed = try result(server.answer(lines[2]))
    #expect(Set(listed.keys) == ["tools"] && (listed["tools"] as? [Object])?.count == 3)
    let answered = try result(server.answer(lines[3]))
    #expect(Set(answered.keys) == ["content", "isError"])
}

@Test func codexIsAnswered() throws {
    var server = started()
    let lines = try recording("codex-2026").map { Data($0.utf8) }
    try #require(lines.count == 2)
    #expect(try result(server.answer(lines[0]))["supportedVersions"] as? [String] == ["2026-07-28"])
    #expect((try result(server.answer(lines[1]))["tools"] as? [Object])?.count == 3)
}

@Test(arguments: [("2025-11-25", "2025-11-25"), ("2025-06-18", "2025-06-18"), ("2024-11-05", "2024-11-05"),
                  ("2025-03-26", "2025-11-25"), ("2031-01-01", "2025-11-25")])
func anOlderClientGetsItsRevisionOrTheNewestOldOne(_ asked: String, _ given: String) throws {
    var server = started()
    let hello = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"\#(asked)","capabilities":{}}}"#
    #expect(try result(server.answer(Data(hello.utf8)))["protocolVersion"] as? String == given)
    #expect(try result(server.answer(Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8))).isEmpty)
}

// MARK: - What it asks of the app

@Test func aRequestNamesTheAgentAndEndsWithTheServer() throws {
    let app = App(.answered(.granted(id: "made-up", seconds: 5_400, pid: 41, lidCausesSleep: true)))
    var server = started(app)
    let answered = try result(server.answer(call("keep_awake", #"{"minutes":90,"reason":"release build"}"#)))
    #expect(answered["isError"] as? Bool == false)
    #expect(try said(answered).hasPrefix("The Mac is held awake until "))
    #expect(try said(answered).contains(" It also ends when the program you run in quits, "))
    // No process was named, and the app must not take the server for one that was.
    #expect(app.asked == [.hold(try LeaseRequest(id: "made-up", holder: "Codex", reason: "release build",
                                                 seconds: 5_400, caller: 41))])
}

@Test func aRequestCanNameItsIDAndTheProcessItWaitsFor() throws {
    let app = App(.answered(.granted(id: "b1", seconds: 60, pid: 977, lidCausesSleep: nil)))
    var server = started(app)
    let answered = try result(server.answer(call("keep_awake", #"{"minutes":1,"reason":"x","id":"b1","pid":977}"#)))
    #expect(try said(answered).hasSuffix(" It also ends when process 977 does. The id is b1."))
    _ = server.answer(call("release", #"{"id":"b1"}"#))
    #expect(app.asked == [.hold(try LeaseRequest(id: "b1", holder: "Codex", reason: "x", seconds: 60, pid: 977,
                                                 caller: 41)),
                          .release(id: "b1")])
}

@Test func theHolderIsTheTitleOrTheNameOrNobodyInParticular() throws {
    func holder(_ info: String, old: Bool) throws -> String? {
        let app = App()
        var server = started(app)
        if old {
            _ = server.answer(Data((#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":"#
                + #"{"protocolVersion":"2025-11-25","capabilities":{}\#(info.isEmpty ? "" : #","clientInfo":"# + info)}}"#).utf8))
        }
        let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","#
            + #""io.modelcontextprotocol/clientCapabilities":{}"#
            + (info.isEmpty ? "" : #","io.modelcontextprotocol/clientInfo":"# + info) + "}"
        _ = server.answer(call("keep_awake", #"{"minutes":1,"reason":"x"}"#, meta: old ? #""_meta":{}"# : meta))
        guard case .hold(let request)? = app.asked.first else { return nil }
        return request.holder
    }
    for old in [false, true] {
        #expect(try holder(#"{"name":"cursor-vscode","title":"Cursor","version":"1"}"#, old: old) == "Cursor")
        #expect(try holder(#"{"name":"cursor-vscode","version":"1"}"#, old: old) == "cursor-vscode")
        #expect(try holder(#"{"name":"cursor-vscode","title":"","version":"1"}"#, old: old) == "cursor-vscode")
        #expect(try holder("", old: old) == "An agent")
    }
}

@Test(arguments: [
    ("keep_awake", "{}", "minutes must be a whole number from 1 to 240."),
    ("keep_awake", #"{"minutes":0,"reason":"x"}"#, "minutes must be a whole number from 1 to 240."),
    ("keep_awake", #"{"minutes":241,"reason":"x"}"#, "minutes must be a whole number from 1 to 240."),
    ("keep_awake", #"{"minutes":1.5,"reason":"x"}"#, "minutes must be a whole number from 1 to 240."),
    ("keep_awake", #"{"minutes":"90","reason":"x"}"#, "minutes must be a whole number from 1 to 240."),
    ("keep_awake", #"{"minutes":true,"reason":"x"}"#, "minutes must be a whole number from 1 to 240."),
    ("keep_awake", #"{"minutes":9223372036854775807,"reason":"x"}"#, "minutes must be a whole number from 1 to 240."),
    ("keep_awake", #"{"minutes":1}"#, "reason must be a text."),
    ("keep_awake", #"{"minutes":1,"reason":7}"#, "reason must be a text."),
    ("keep_awake", #"{"minutes":1,"reason":" "}"#, "The reason must say what the Mac has to stay awake for."),
    ("keep_awake", #"{"minutes":1,"reason":"x","pid":0}"#, "pid must be a process number."),
    ("keep_awake", #"{"minutes":1,"reason":"x","pid":4294967297}"#, "pid must be a process number."),
    ("keep_awake", #"{"minutes":1,"reason":"x","id":3}"#, "id must be a text."),
    ("keep_awake", #"{"minutes":1,"reason":"x","hours":3}"#, "keep_awake takes no \"hours\"."),
    ("release", "{}", "id must be a text."),
    ("power_status", #"{"verbose":true}"#, "power_status takes no \"verbose\"."),
])
func aWrongArgumentIsToldToTheAgentAndAsksNothing(_ tool: String, _ arguments: String, _ words: String) throws {
    let app = App(status: .answered(state, json: Data()))
    var server = started(app)
    let answered = try result(server.answer(call(tool, arguments)))
    #expect(answered["isError"] as? Bool == true)
    #expect(try said(answered) == words)
    #expect(app.asked.isEmpty)
}

@Test func aRefusalAndSilenceAreErrorsWithWords() throws {
    func said(by outcome: ControlOutcome) throws -> String {
        var server = started(App(outcome))
        let answered = try result(server.answer(call("keep_awake", #"{"minutes":1,"reason":"x"}"#)))
        #expect(answered["isError"] as? Bool == true)
        return try CoffeeBarClientTests.said(answered)
    }
    #expect(try said(by: .answered(.refused(.off)))
            == Words.of(.refused(.off), at: Date()))
    #expect(try said(by: .answered(.unknown)) == "There is no request with that id. It may have ended by itself.")
    #expect(try said(by: .nothing(.notRunning)).hasPrefix("coffee-bar is not running"))
    #expect(try said(by: .nothing(.noAnswer)).hasSuffix(" for the request made-up."))

    var server = started(App(status: .nothing(.otherVersion)))
    let answered = try result(server.answer(call("power_status", "{}")))
    #expect(answered["isError"] as? Bool == true)
    #expect(try CoffeeBarClientTests.said(answered).contains("another version"))
}

// MARK: - The tools as a client reads them

@Test func theToolsSayWhatTheyTakeAndWhatTheyDo() throws {
    var server = started()
    let list = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{\#(modern)}}"#.utf8)
    let kept = server.answer(list)
    let answer = try #require(kept)
    #expect(server.answer(list) == answer, "a client keeps the list by its bytes")
    let tools = try #require(try result(answer)["tools"] as? [Object])
    func schema(_ index: Int) -> Object { tools[index]["inputSchema"] as? Object ?? [:] }
    func properties(_ index: Int) -> [String: Object] { schema(index)["properties"] as? [String: Object] ?? [:] }

    #expect(properties(0).mapValues { $0["type"] as? String }
            == ["minutes": "integer", "reason": "string", "id": "string", "pid": "integer"])
    #expect(schema(0)["required"] as? [String] == ["minutes", "reason"])
    #expect(properties(0)["minutes"]?["minimum"] as? Int == 1 && properties(0)["minutes"]?["maximum"] as? Int == 240)
    #expect(properties(1).keys.sorted() == ["id"] && schema(1)["required"] as? [String] == ["id"])
    #expect(properties(2).isEmpty)
    for index in tools.indices {
        #expect(schema(index)["type"] as? String == "object")
        #expect(schema(index)["additionalProperties"] as? Bool == false)
        #expect((tools[index]["description"] as? String)?.isEmpty == false)
    }
    // A session can end long before the program does.
    #expect((tools[0]["description"] as? String)?.contains("without pid, when the program you run in quits") == true)
    #expect((tools[2]["description"] as? String)?.contains("quoted from the programs that asked") == true)
    // Codex asks the user before a tool that may destroy or reach outside.
    let hints = tools.map { $0["annotations"] as? Object ?? [:] }
    #expect(hints.map { $0["readOnlyHint"] as? Bool } == [false, false, true])
    #expect(hints.prefix(2).allSatisfy { $0["destructiveHint"] as? Bool == false })
    #expect(hints.allSatisfy { $0["openWorldHint"] as? Bool == false })
}

// MARK: - What is no request

@Test(arguments: [
    ("no json", -32_700, "null"),
    ("[]", -32_600, "null"),
    ("7", -32_600, "null"),
    (#"{"id":3,"method":"ping"}"#, -32_600, "3"),
    (#"{"jsonrpc":"1.0","id":3,"method":"ping"}"#, -32_600, "3"),
    (#"{"jsonrpc":"2.0","id":3}"#, -32_600, "3"),
    (#"{"jsonrpc":"2.0","id":[3],"method":"ping"}"#, -32_600, "null"),
    (#"{"jsonrpc":"2.0","id":3,"method":7}"#, -32_600, "3"),
    (#"{"jsonrpc":"2.0","id":3,"method":"resources/list","params":{\#(modern)}}"#, -32_601, "3"),
    (#"{"jsonrpc":"2.0","id":3,"method":"ping","params":{\#(modern)}}"#, -32_601, "3"),
    // Neither a revision in the request nor a greeting before it.
    (#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#, -32_602, "3"),
    (#"{"jsonrpc":"2.0","id":3,"method":"server/discover","params":{"_meta":{}}}"#, -32_602, "3"),
    (#"{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}"#,
     -32_602, "3"),
    (#"{"jsonrpc":"2.0","id":3,"method":"initialize","params":{}}"#, -32_602, "3"),
    (#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"sleep_now",\#(modern)}}"#, -32_602, "3"),
    (#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{\#(modern)}}"#, -32_602, "3"),
    (#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"release","arguments":[],\#(modern)}}"#, -32_602, "3"),
] as [(String, Int, String)])
func whatIsNoRequestIsRefusedByCode(_ line: String, _ code: Int, _ id: String) throws {
    var server = started()
    let answered = try object(server.answer(Data(line.utf8)))
    #expect(answered["result"] == nil)
    #expect(answered.keys.contains("id") && "\(answered["id"] ?? "")" == (id == "null" ? "<null>" : id))
    let error = try #require(answered["error"] as? Object)
    #expect(error["code"] as? Int == code)
    #expect((error["message"] as? String)?.isEmpty == false)
}

@Test func aRevisionNobodyHereKnowsGetsTheListOfThoseThatAre() throws {
    var server = started()
    let line = #"{"jsonrpc":"2.0","id":3,"method":"tools/list","params":"#
        + modern.replacing("2026-07-28", with: "2027-01-01").replacing(#""_meta""#, with: #"{"_meta""#) + "}}"
    let error = try #require(try object(server.answer(Data(line.utf8)))["error"] as? Object)
    #expect(error["code"] as? Int == -32_022)
    let data = try #require(error["data"] as? Object)
    #expect(data["supported"] as? [String] == ["2026-07-28"] && data["requested"] as? String == "2027-01-01")
}

@Test(arguments: [
    #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#,
    #"{"jsonrpc":"2.0","method":"nobody/knows"}"#,
    #"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"release","arguments":{"id":"b1"}}}"#,
])
func aNotificationIsNeitherAnsweredNorActedOn(_ line: String) {
    let app = App()
    var server = started(app)
    #expect(server.answer(Data(line.utf8)) == nil)
    #expect(app.asked.isEmpty)
}

@Test func anIDComesBackAsItWas() throws {
    var server = started()
    for id in [#""a\nb""#, "-4", "9007199254740993", #""7""#] {
        let given = server.answer(Data(#"{"jsonrpc":"2.0","id":\#(id),"method":"x"}"#.utf8))
        let answer = try #require(given)
        #expect(String(decoding: answer, as: UTF8.self).contains(#""id":\#(id)"#))
    }
}

// MARK: - Lines

@Test func linesAreTakenApartHoweverTheyArrive() {
    func lines(_ chunks: [String]) -> [MCPLines.Line] {
        var rest = chunks.map { Data($0.utf8) }[...]
        var lines = MCPLines(longest: 5) { rest.popFirst() ?? Data() }
        return Array(IteratorSequence(AnyIterator { lines.next() }))
    }
    let data = { (text: String) in MCPLines.Line.text(Data(text.utf8)) }
    #expect(lines([]) == [])
    #expect(lines(["ab\ncd\n"]) == [data("ab"), data("cd")])
    #expect(lines(["a", "b\nc", "d", "\n"]) == [data("ab"), data("cd")])
    #expect(lines(["\n\r\nab\r\n"]) == [data("ab")], "an empty line is nothing")
    #expect(lines(["ab"]) == [data("ab")], "the last line may lack its end")
    #expect(lines(["12345\n123456\nab\n"]) == [data("12345"), .tooLong, data("ab")])
    #expect(lines(["123456", "7890123", "4\nab\n"]) == [.tooLong, data("ab")])
    #expect(lines(["1234567"]) == [.tooLong])
}
