// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import Testing
import CoffeeBarCore
@testable import CoffeeBarIngest

// The BUILT `coffeebar`, as an agent runs it, against a real socket.

private struct Ran: Equatable {
    let status: Int32
    let output: String
    let error: String
}

/// Runs the command and ends it after twenty seconds: it must answer by itself.
private func coffeebar(_ arguments: [String], socket: String? = nil, underProfile profile: String? = nil,
                       input: FileHandle = .nullDevice) throws -> Ran {
    let process = Process(), output = Pipe(), error = Pipe()
    let command = [try builtProduct("coffeebar")] + arguments + (socket.map { ["--socket", $0] } ?? [])
    let line = profile.map { ["/usr/bin/sandbox-exec", "-p", $0] + command } ?? command
    process.executableURL = URL(fileURLWithPath: line[0])
    process.arguments = Array(line.dropFirst())
    process.standardInput = input
    process.standardOutput = output
    process.standardError = error
    defer { for pipe in [output, error] { try? pipe.fileHandleForReading.close() } }
    try process.run()
    let pid = process.processIdentifier
    let watchdog = DispatchWorkItem { kill(pid, SIGKILL) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: watchdog)
    defer { watchdog.cancel() }
    let said = [output, error].map { String(decoding: $0.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
    process.waitUntilExit()
    return Ran(status: process.terminationStatus, output: said[0], error: said[1])
}

private func expect(_ arguments: [String], socket: String, _ status: Int32, output: String = "", error: String = "",
                    at location: SourceLocation = #_sourceLocation) throws {
    let ran = try coffeebar(arguments, socket: socket)
    #expect(ran == Ran(status: status, output: output, error: error), sourceLocation: location)
}

/// What the app was asked.
private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [ControlRequest] = []
    var requests: [ControlRequest] { lock.withLock { kept } }
    func keep(_ request: ControlRequest) { lock.withLock { kept.append(request) } }
}

/// Runs `body` with a listener that gives `answer` to every request.
private func serving(_ answer: ControlAnswer, status: IngestStatus? = nil,
                     _ body: (String, Asked) throws -> Void) throws {
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let asked = Asked()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    listener.serveControl { asked.keep($0); return answer }
    listener.serveStatus { status }
    try listener.start { _, _ in }
    try requireReady(listener)
    try body(sandbox.path, asked)
}

private let state = IngestStatus(
    version: "t", intent: .auto, standing: .auto, holding: true, because: .requests, working: 0, attention: 0, waiting: 0, done: 0,
    power: .init(source: .ac, charge: 80, floor: 15), memoryPressure: .normal,
    heavyWork: HeavyWork(memory: .normal, loadPerCore: 0.5, heat: .nominal), lidCausesSleep: true, sleepDisabled: false,
    leases: [.init(id: "b1", holder: "Codex", reason: "release build", secondsLeft: 540)],
    requestsPausedFor: nil, refuses: nil, appsToQuit: nil, hookHealth: .wired, hooks: [:], listening: true)

@Test func theCommandAsksTheAppAndSaysWhatItAnswered() throws {
    try serving(.granted(id: "b1", seconds: 5_400, lidCausesSleep: true)) { path, asked in
        let ran = try coffeebar(["hold", "--for", "90m", "--reason", "release build", "--id", "b1"], socket: path)
        #expect(ran.status == 0 && ran.error == "", "\(ran)")
        #expect(ran.output.hasPrefix("The Mac is held awake until "), "\(ran)")
        #expect(ran.output.hasSuffix(" The id is b1. Closing the lid still puts the Mac to sleep.\n"), "\(ran)")
        #expect(asked.requests == [.hold(try LeaseRequest(id: "b1", holder: "Command line", reason: "release build",
                                                          seconds: 5_400))])
    }
}

@Test func whatIsReleasedAndWhatIsUnknownExitDifferently() throws {
    try serving(.released) { path, asked in
        try expect(["release", "b1"], socket: path, 0, output: "Released.\n")
        #expect(asked.requests == [.release(id: "b1")])
    }
    try serving(.unknown) { path, _ in
        try expect(["release", "b1"], socket: path, 3,
                   error: "There is no request with that id. It may have ended by itself.\n")
    }
}

@Test func aRefusalAndAnInvalidRequestExitThree() throws {
    try serving(.refused(.off)) { path, _ in
        try expect(["hold", "--for=1h", "--reason=x"], socket: path, 3,
                   error: "Refused: the user has set coffee-bar to Off, which also counts while it is On for a while. "
                       + "Only the user can change that, in its menu.\n")
    }
    // The app answers 400 and says in the body what is wrong.
    try serving(.invalid("There is no process 41.")) { path, _ in
        try expect(["hold", "--for=1h", "--reason=x", "--pid=41"], socket: path, 3,
                   error: "There is no process 41.\n")
    }
}

@Test func theStatusIsReadInWordsAndAsItCame() throws {
    try serving(.released, status: state) { path, _ in
        let words = try coffeebar(["status"], socket: path)
        #expect(words.status == 0 && words.error == "", "\(words)")
        #expect(words.output.hasPrefix("The Mac is held awake: "), "\(words)")
        #expect(words.output.hasSuffix("\n- b1, 9 min left: \"Codex\" for \"release build\"\n"), "\(words)")

        let json = try coffeebar(["status", "--json"], socket: path)
        #expect(json.status == 0 && json.error == "", "\(json)")
        let read = try JSONDecoder().decode(IngestStatus.self, from: Data(json.output.utf8))
        #expect(read == state)
    }
}

@Test func withNoAppTheCommandExitsFourAndSaysSo() throws {
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    try sandbox.makeDirectory()
    for line in [["hold", "--for=1h", "--reason=x"], ["release", "b1"], ["status"], ["status", "--json"]] {
        try expect(line, socket: sandbox.path, 4,
                   error: "coffee-bar is not running, so it holds nothing. The user can open it from Applications.\n")
    }
}

@Test func inASandboxTheCommandExitsFourAndNamesTheSandbox() throws {
    try serving(.released, status: state) { path, asked in
        let closed = "(version 1)(allow default)(deny network*)"
        let ran = try coffeebar(["release", "b1"], socket: path, underProfile: closed)
        #expect(ran.status == 4 && ran.output == "", "\(ran)")
        #expect(ran.error == "A sandbox keeps this program from coffee-bar, so nothing was asked. "
                + "The keep_awake tool of the coffee-bar MCP server works from there.\n")
        #expect(asked.requests.isEmpty)
        // The same line works where the profile lets it through.
        let open = try coffeebar(["release", "b1"], socket: path, underProfile: "(version 1)(allow default)")
        #expect(open.status == 0, "\(open)")
    }
}

@Test func aMistakeInTheLineExitsSixtyFourAndAsksNothing() throws {
    try serving(.released) { path, asked in
        let ran = try coffeebar(["hold", "--for=5h", "--reason=x"], socket: path)
        #expect(ran.status == 64 && ran.output == "", "\(ran)")
        #expect(ran.error.hasPrefix("coffeebar: \"5h\" is no time to hold for."), "\(ran)")
        #expect(ran.error.contains("usage: coffeebar hold "), "\(ran)")
        #expect(asked.requests.isEmpty)
    }
    let help = try coffeebar(["--help"])
    #expect(help.status == 0 && help.error == "" && help.output.hasPrefix("usage: coffeebar hold "), "\(help)")
}

// MARK: - Another version of the app

/// Listens at `path` and answers the way it is told to, one connection after the other.
private final class ScriptedApp: @unchecked Sendable {
    private let descriptor: Int32
    private let done = DispatchSemaphore(value: 0)

    init(at path: String, answer: @escaping @Sendable (_ requestLine: Substring) -> String) throws {
        let opened = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(opened >= 0)
        descriptor = opened
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(opened, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0 && listen(opened, 4) == 0)
        Thread.detachNewThread { [done] in
            while true {
                let peer = accept(opened, nil, nil)
                guard peer >= 0 else { break }
                // The command may have given up. That must not end the test run.
                var on: Int32 = 1
                setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                var bytes = [UInt8](repeating: 0, count: 4_096)
                let count = max(0, Darwin.read(peer, &bytes, bytes.count))
                let line = String(decoding: bytes[..<count], as: UTF8.self).prefix { $0 != "\r\n" }
                let reply = Array(answer(line).utf8)
                _ = Darwin.write(peer, reply, reply.count)
                Darwin.close(peer)
            }
            done.signal()
        }
    }

    func stop() {
        shutdown(descriptor, SHUT_RDWR)
        Darwin.close(descriptor)
        _ = done.wait(timeout: .now() + 3)
    }
}

@Test func aStatusOfAnotherSchemaIsNotReadAsThisOne() throws {
    // The same keys may mean something else there.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    try sandbox.makeDirectory()
    let known = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
    let body = known.replacing("\"schemaVersion\":2", with: "\"schemaVersion\":3")
    try #require(body != known)
    let app = try ScriptedApp(at: sandbox.path) { _ in "HTTP/1.1 200 OK\r\n\r\n" + body }
    defer { app.stop() }
    let ran = try coffeebar(["status"], socket: sandbox.path)
    #expect(ran.status == 4 && ran.error.contains("another version"), "\(ran)")
}

@Test func anOlderAppIsNamedAsOneAndNotAsSilence() throws {
    // What v0.3.1 answers: it has no route to hold, and its status is schema 1.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    try sandbox.makeDirectory()
    let app = try ScriptedApp(at: sandbox.path) { line in
        guard line.hasPrefix("GET /status ") else {
            return "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        let body = #"{"attention":0,"holding":true,"hookHealth":{"state":"wired"},"intent":"auto","#
            + #""listening":true,"schemaVersion":1,"version":"0.3.1","working":1}"#
        return "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    }
    defer { app.stop() }
    for line in [["hold", "--for=1h", "--reason=x"], ["release", "b1"], ["status"], ["status", "--json"]] {
        try expect(line, socket: sandbox.path, 4,
                   error: "The coffee-bar that is running is another version than this program. "
                       + "The user has to quit it and open it again.\n")
    }
}

@Test(arguments: ["", "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\n\r\n", "HTTP/1.1 200 OK\r\n"])
func anAppThatDoesNotAnswerIsNotTakenForAYes(_ reply: String) throws {
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    try sandbox.makeDirectory()
    let app = try ScriptedApp(at: sandbox.path) { _ in reply }
    defer { app.stop() }
    let ran = try coffeebar(["hold", "--for=1h", "--reason=x"], socket: sandbox.path)
    #expect(ran.status == 4 && ran.output == "", "\(ran)")
    #expect(ran.error.hasPrefix("coffee-bar did not answer in time. Read the status before you ask again"), "\(ran)")
}

// MARK: - The tools

@Test func theServerAnswersEachLineBeforeTheNextOneComes() throws {
    // A client keeps the pipe open and waits. The file in the test below ends.
    let process = Process(), input = Pipe(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: try builtProduct("coffeebar"))
    process.arguments = ["mcp", "--socket", "/nobody/listens"]
    process.standardInput = input
    process.standardOutput = output
    let writer = input.fileHandleForWriting
    _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
    defer { try? output.fileHandleForReading.close() }
    try process.run()
    let watchdog = DispatchWorkItem { process.terminate() }
    DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: watchdog)
    defer { watchdog.cancel() }
    for id in 1...2 {
        try writer.write(contentsOf: Data((#"{"jsonrpc":"2.0","id":\#(id),"method":"nothing"}"# + "\n").utf8))
        let answer = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        #expect(answer.contains(#""id":\#(id)"#), "line \(id) was not answered while the pipe was open")
    }
    try writer.close()
    process.waitUntilExit()
    #expect(process.terminationReason == .exit && process.terminationStatus == 0)
}

@Test func theServerAnswersOverItsInputUntilThatEnds() throws {
    // What Claude Code sent, then a line no client should send, then one more.
    let recorded = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Fixtures/mcp/claude-2026.jsonl"))
    let last = #"{"jsonrpc":"2.0","id":"last","method":"nothing"}"#
    let input = recorded + Data(repeating: UInt8(ascii: "x"), count: 1_048_577) + Data("\n\(last)\n".utf8)
    let file = FileManager.default.temporaryDirectory.appending(path: "cb-mcp-\(UUID().uuidString)")
    try input.write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }

    try serving(.released, status: state) { path, _ in
        let ran = try coffeebar(["mcp"], socket: path, input: try FileHandle(forReadingFrom: file))
        #expect(ran.status == 0 && ran.error == "", "\(ran)")
        let answers = try ran.output.split(separator: "\n").map {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] ?? [:]
        }
        #expect(answers.map { "\($0["id"] ?? "")" } == ["server-discover-probe-1", "0", "1", "<null>", "last"])
        #expect(answers.map { ($0["error"] as? [String: Any])?["code"] as? Int } == [nil, nil, nil, -32_600, -32_602])
        #expect(ran.output.contains("The Mac is held awake: "), "\(ran)")
    }
}
