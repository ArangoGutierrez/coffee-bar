// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Darwin
import Foundation

/// `coffeebar mcp`: offers the requests to an agent as tools.
///
/// An agent runs its commands in a sandbox that keeps them from the socket. It
/// starts its MCP servers itself, outside of that sandbox, so a tool reaches the
/// app where the command cannot.
///
/// It speaks the Model Context Protocol over standard input and output, one
/// JSON-RPC message a line. In the revision of 2026-07-28 every request says for
/// itself which revision it is in; the revisions before it begin with a greeting
/// that holds until the process ends. Claude Code and Codex speak the first and
/// fall back to the second, and other clients know only the second.
struct MCPServer {
    private static let revision = "2026-07-28"
    /// Those with a greeting, newest first. The one of 2025-03-26 is left out: it
    /// lets a client send several messages as one.
    private static let olderRevisions = ["2025-11-25", "2025-06-18", "2024-11-05"]
    private static let longestLine = 1_048_576

    private enum Meta {
        static let revision = "io.modelcontextprotocol/protocolVersion"
        static let client = "io.modelcontextprotocol/clientInfo"
        static let capabilities = "io.modelcontextprotocol/clientCapabilities"
        static let server = "io.modelcontextprotocol/serverInfo"
    }

    private let info: JSONValue
    private let control: any ControlSending
    private let pid: Int32
    private let newID: () -> String
    private var isGreeted = false
    /// What the client said of itself when it greeted.
    private var client: JSONValue?

    init(version: String, control: any ControlSending, pid: Int32,
         newID: @escaping () -> String = { LeaseRequest.newID() }) {
        info = ["name": "coffee-bar", "title": "coffee-bar", "version": .text(version)]
        self.control = control
        self.pid = pid
        self.newID = newID
    }

    /// Serves until standard input ends. That ends every request of this session
    /// that names no other process.
    static func run(with control: any ControlSending) -> Never {
        var server = MCPServer(version: AppVersion.display(from: Bundle.main.infoDictionary), control: control,
                               pid: getpid())
        var lines = MCPLines(longest: longestLine) { FileHandle.standardInput.availableData }
        while let line = lines.next() {
            let answer: Data?
            switch line {
            case .text(let text): answer = server.answer(text)
            case .tooLong:
                answer = encoded(.failure(Refusal(.invalidRequest, "The line is longer than \(longestLine) bytes.")),
                                 to: .null)
            }
            if let answer { FileHandle.standardOutput.write(answer + Data("\n".utf8)) }
        }
        exit(EXIT_SUCCESS)
    }

    // MARK: - One message

    private struct Refusal: Error {
        enum Code: Int {
            case unreadable = -32_700
            case invalidRequest = -32_600
            case unknownMethod = -32_601
            case invalidParameters = -32_602
            case unknownRevision = -32_022
        }

        let code: Code
        let words: String
        let data: JSONValue?

        init(_ code: Code, _ words: String, data: JSONValue? = nil) {
            self.code = code
            self.words = words
            self.data = data
        }
    }

    /// The answer, without the end of its line. `nil` to a notification.
    mutating func answer(_ line: Data) -> Data? {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line) else {
            return Self.encoded(.failure(Refusal(.unreadable, "This is no JSON.")), to: .null)
        }
        var id = JSONValue.null
        switch message["id"] {
        case .text?, .integer?: id = message["id"] ?? .null
        case nil where message["method"] != nil && message["jsonrpc"] == "2.0": return nil
        default: return Self.encoded(.failure(Refusal(.invalidRequest, "The request needs an id.")), to: .null)
        }
        guard message["jsonrpc"] == "2.0", let method = message["method"]?.text else {
            return Self.encoded(.failure(Refusal(.invalidRequest, "This is no JSON-RPC 2.0 request.")), to: id)
        }
        do {
            return Self.encoded(.success(try result(of: method, message["params"] ?? [:])), to: id)
        } catch {
            return Self.encoded(.failure(error), to: id)
        }
    }

    private static func encoded(_ outcome: Result<[String: JSONValue], Refusal>, to id: JSONValue) -> Data {
        var answer: [String: JSONValue] = ["jsonrpc": "2.0", "id": id]
        switch outcome {
        case .success(let result): answer["result"] = .object(result)
        case .failure(let refusal):
            var error: [String: JSONValue] = ["code": .integer(refusal.code.rawValue), "message": .text(refusal.words)]
            error["data"] = refusal.data
            answer["error"] = .object(error)
        }
        let encoder = JSONEncoder()
        // The same answer in the same bytes, or a client cannot keep the tool list.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Numbers that are not finite cannot be written, and none can be read.
        return (try? encoder.encode(JSONValue.object(answer))) ?? Data()
    }

    // MARK: - The two ways to speak

    private mutating func result(of method: String, _ parameters: JSONValue) throws(Refusal) -> [String: JSONValue] {
        if method == "initialize" { return try greet(parameters) }
        let meta = parameters["_meta"]
        if let revision = meta?[Meta.revision]?.text {
            return try result(of: method, parameters, in: revision, meta: meta)
        }
        guard isGreeted else {
            throw Refusal(.invalidParameters, "The request says no protocol version, and nobody has initialized.")
        }
        switch method {
        case "ping": return [:]
        case "tools/list": return ["tools": Self.tools]
        case "tools/call": return try call(parameters, for: client)
        default: throw Refusal(.unknownMethod, "There is no method \"\(method)\".")
        }
    }

    private mutating func greet(_ parameters: JSONValue) throws(Refusal) -> [String: JSONValue] {
        guard let asked = parameters["protocolVersion"]?.text else {
            throw Refusal(.invalidParameters, "initialize needs a protocolVersion.")
        }
        isGreeted = true
        client = parameters["clientInfo"]
        let known = Self.olderRevisions.contains(asked) ? asked : Self.olderRevisions[0]
        return ["protocolVersion": .text(known), "capabilities": ["tools": [:]], "serverInfo": info,
                "instructions": .text(MCPTool.instructions)]
    }

    private func result(of method: String, _ parameters: JSONValue, in revision: String,
                        meta: JSONValue?) throws(Refusal) -> [String: JSONValue] {
        guard revision == Self.revision else {
            throw Refusal(.unknownRevision, "Unsupported protocol version",
                          data: ["supported": [.text(Self.revision)], "requested": .text(revision)])
        }
        guard meta?[Meta.capabilities]?.members != nil else {
            throw Refusal(.invalidParameters, "The request needs \(Meta.capabilities) in its _meta.")
        }
        var result: [String: JSONValue]
        switch method {
        case "server/discover":
            result = ["supportedVersions": [.text(Self.revision)], "capabilities": ["tools": [:]],
                      "instructions": .text(MCPTool.instructions), "_meta": .object([Meta.server: info])]
        case "tools/list": result = ["tools": Self.tools]
        case "tools/call": result = try call(parameters, for: meta?[Meta.client])
        default: throw Refusal(.unknownMethod, "There is no method \"\(method)\".")
        }
        result["resultType"] = "complete"
        if method != "tools/call" {
            // How long a client may keep it. Another version of the app may
            // answer after that.
            result["ttlMs"] = 60_000
            result["cacheScope"] = "private"
        }
        return result
    }

    // MARK: - The tools

    private static let bound = " It ends with this session. For work that goes on after that, name its process with pid."
    private static let tools = JSONValue.list(MCPTool.allCases.map(\.definition))

    private func call(_ parameters: JSONValue, for client: JSONValue?) throws(Refusal) -> [String: JSONValue] {
        guard let name = parameters["name"]?.text, let tool = MCPTool(rawValue: name) else {
            throw Refusal(.invalidParameters, "There is no tool \"\(parameters["name"]?.text ?? "")\".")
        }
        guard let arguments = (parameters["arguments"] ?? [:]).members else {
            throw Refusal(.invalidParameters, "The arguments must be an object.")
        }
        let (words, isError) = said(by: tool, arguments, for: client)
        return ["content": [["type": "text", "text": .text(words)]], "isError": .bool(isError)]
    }

    /// A model reads the words, also the ones about its own mistakes.
    private func said(by tool: MCPTool, _ arguments: [String: JSONValue],
                      for client: JSONValue?) -> (String, isError: Bool) {
        let names = [client?["title"]?.text, client?["name"]?.text].compactMap(\.self)
        let holder = names.first { !$0.isEmpty } ?? "An agent"
        do {
            guard let request = try tool.request(from: arguments, holder: holder, pid: pid, newID: newID) else {
                switch control.status() {
                case .answered(let status, _): return (Words.of(status), false)
                case .nothing(let silence): return (Words.of(silence), true)
                }
            }
            switch control.send(request) {
            case .answered(let answer):
                // An agent took such a request for one that outlives it.
                let isBound = tool == .keepAwake && answer.isYes && arguments["pid"] == nil
                return (Words.of(answer, at: Date()) + (isBound ? Self.bound : ""), !answer.isYes)
            case .nothing(let silence): return (Words.of(silence), true)
            }
        } catch {
            return (error.words, true)
        }
    }
}
