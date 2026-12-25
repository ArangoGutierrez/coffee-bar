// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import CoffeeBarCore

/// The caller typed something this program does not take.
struct UsageProblem: Error, Equatable {
    let words: String
}

/// `coffeebar`: asks the running app to keep the Mac awake, and reads its state.
public enum Command: Equatable {
    case hold(LeaseRequest)
    case release(id: String)
    case status(json: Bool)
    case mcp
    case help

    /// What a script can tell apart.
    private enum Exit {
        static let refused: Int32 = 3
        static let unreachable: Int32 = 4
    }

    static let usage = """
        usage: coffeebar hold --for TIME --reason TEXT [--id ID] [--pid PID] [--as NAME]
               coffeebar release ID
               coffeebar status [--json]
               coffeebar mcp
               coffeebar hook --tool NAME

        Asks a running coffee-bar to keep this Mac awake.

          hold       holds it for TIME, such as 90m, 2h or 1h30m, from 1m to 4h.
                     The same ID again extends the request. With PID it ends when
                     that process does. NAME says who asks.
          release    ends a request.
          status     says what is held and why, how much charge is left, and
                     whether there is room for heavy work.
          mcp        offers these three to an agent as tools, over its standard
                     input and output.
          hook       passes on an event of an agent, from its standard input.

        --socket PATH, with any of them, talks to a coffee-bar that listens there.

        Exits 0 when it is done, 3 when coffee-bar says no, 4 when no answer came
        that can be used, and 64 for a mistake in the command. After a 4 the message
        says whether the request may be in force all the same. Under an agent, hook
        exits 0 whatever happens.

        """

    public static func run(_ arguments: [String]) -> Never {
        if arguments.first == "hook" { HookCommand.run(Array(arguments.dropFirst()), as: "coffeebar hook") }
        do {
            let (command, socket) = try parse(arguments)
            let path = socket ?? HookShim.socketPath(inHome: FileManager.default.homeDirectoryForCurrentUser)
            perform(command, with: SocketControl(path: path))
        } catch {
            say("coffeebar: \(error.words)\n\n\(usage)", to: .standardError)
            exit(EX_USAGE)
        }
    }

    private static func perform(_ command: Command, with control: any ControlSending) -> Never {
        switch command {
        case .help:
            say(usage, to: .standardOutput)
            exit(EXIT_SUCCESS)
        case .hold(let request): ask(.hold(request), of: control)
        case .release(let id): ask(.release(id: id), of: control)
        case .mcp: MCPServer.run(with: control)
        case .status(let json):
            switch control.status() {
            case .nothing(let silence): fail(silence, after: nil)
            case .answered(let status, let raw):
                say((json ? String(decoding: raw, as: UTF8.self) : Words.of(status)) + "\n", to: .standardOutput)
                exit(EXIT_SUCCESS)
            }
        }
    }

    private static func ask(_ request: ControlRequest, of control: any ControlSending) -> Never {
        switch control.send(request) {
        case .nothing(let silence): fail(silence, after: request)
        case .answered(let answer):
            say(Words.of(answer, at: Date()) + "\n", to: answer.isYes ? .standardOutput : .standardError)
            exit(answer.isYes ? EXIT_SUCCESS : Exit.refused)
        }
    }

    private static func fail(_ silence: Silence, after request: ControlRequest?) -> Never {
        // Agents run commands in a sandbox, and their MCP servers outside of it.
        let hint = silence == .blocked ? " The keep_awake tool of the coffee-bar MCP server works from there." : ""
        say(Words.of(silence, after: request) + hint + "\n", to: .standardError)
        exit(Exit.unreachable)
    }

    private static func say(_ words: String, to file: FileHandle) { file.write(Data(words.utf8)) }

    // MARK: - Reading what was typed

    /// The command, and the socket when one was named.
    static func parse(_ arguments: [String],
                      newID: () -> String = { LeaseRequest.newID() })
        throws(UsageProblem) -> (Command, socket: String?) {
        guard let name = arguments.first else { throw UsageProblem(words: "say what to do.") }
        var typed = Typed()
        switch name {
        case "hold": try typed.read(arguments.dropFirst(), options: ["for", "reason", "id", "pid", "as", "socket"])
        case "release": try typed.read(arguments.dropFirst(), options: ["socket"], words: 1)
        case "mcp": try typed.read(arguments.dropFirst(), options: ["socket"])
        case "status": try typed.read(arguments.dropFirst(), options: ["socket"], flags: ["json"])
        case "help", "--help", "-h": return (.help, nil)
        default: throw UsageProblem(words: "there is no command \"\(name)\".")
        }
        if typed.wantsHelp { return (.help, nil) }
        switch name {
        case "hold": return (.hold(try request(from: typed, newID: newID)), typed.options["socket"])
        case "release":
            guard let id = typed.words.first else { throw UsageProblem(words: "release needs the id of a request.") }
            return (.release(id: id), typed.options["socket"])
        case "mcp": return (.mcp, typed.options["socket"])
        default: return (.status(json: typed.flags.contains("json")), typed.options["socket"])
        }
    }

    private static func request(from typed: Typed, newID: () -> String) throws(UsageProblem) -> LeaseRequest {
        guard let time = typed.options["for"] else { throw UsageProblem(words: "hold needs --for with a time.") }
        guard let reason = typed.options["reason"] else {
            throw UsageProblem(words: "hold needs --reason. The user sees it in the menu.")
        }
        var pid: Int32?
        if let number = typed.options["pid"] {
            guard let process = Int32(number), process > 0 else {
                throw UsageProblem(words: "\"\(number)\" is no process number.")
            }
            pid = process
        }
        let seconds = try HoldTime.seconds(time)
        do {
            return try LeaseRequest(id: typed.options["id"] ?? newID(), holder: typed.options["as"] ?? "Command line",
                                    reason: reason, seconds: seconds, pid: pid)
        } catch {
            throw UsageProblem(words: error.words)
        }
    }

    /// Options as `--name value` and as `--name=value`.
    private struct Typed {
        var options: [String: String] = [:]
        var flags: Set<String> = []
        var words: [String] = []
        var wantsHelp = false

        mutating func read(_ arguments: ArraySlice<String>, options known: Set<String>,
                           flags knownFlags: Set<String> = [], words most: Int = 0) throws(UsageProblem) {
            var rest = arguments
            while let next = rest.popFirst() {
                if next == "--help" || next == "-h" { wantsHelp = true; continue }
                guard next.hasPrefix("--") else {
                    guard words.count < most else { throw UsageProblem(words: "\"\(next)\" is one word too many.") }
                    words.append(next)
                    continue
                }
                let parts = next.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = String(parts[0])
                if knownFlags.contains(name), parts.count == 1 { flags.insert(name); continue }
                guard known.contains(name) else { throw UsageProblem(words: "there is no option \"\(next)\" here.") }
                guard let value = parts.count == 2 ? String(parts[1]) : rest.popFirst() else {
                    throw UsageProblem(words: "--\(name) needs a value.")
                }
                options[name] = value
            }
        }
    }
}
