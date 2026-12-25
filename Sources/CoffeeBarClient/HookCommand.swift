// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Darwin
import CoffeeBarCore

/// The one command a user wires into an agent's hooks.
///
/// Before this existed the user pasted a bespoke `curl` line per hook, six times
/// in `docs/QUICKSTART.md` alone, each one hardcoding the socket path and the
/// endpoint. Codex and Cursor need DIFFERENT endpoints, so three long lines had
/// to be copied and kept apart. This makes an adapter one binary and one flag.
///
/// **Two rules govern everything below, and both come from
/// `docs/coffee-bar-HANDOFF.md`.**
///
/// 1. Never exit non-zero. A hook that fails holds up the agent, and none of the
///    conditions here are the user's fault or the user's problem: the app not
///    running is the normal state.
/// 2. Never write to standard output. Codex and Claude Code both read a hook's
///    stdout as a DECISION, so one stray byte there can veto a tool call.
///    Diagnostics go to standard error, and they name the STATUS only.
///
/// **It is a PIPE.** Design §7 and `SECURITY.md` put the privacy boundary in the
/// listener, which drops the transcript path and the assistant reply at the
/// decode boundary. Nothing here parses the body, writes it to a file, or puts
/// it in a diagnostic.
public enum HookCommand {

    /// The ONLY way anything leaves this process. `stdout` is never touched.
    private static func warn(_ message: String) {
        FileHandle.standardError.write(Data("coffeebar-hook: \(message)\n".utf8))
    }

    private static let usage = """
        usage: coffeebar-hook [--tool=<name>] [--socket=<path>]

        Reads one hook payload on standard input and posts it to a running
        coffee-bar. Wire it as the command of an agent hook.

          --tool=<name>    which agent sent the payload; one of
                           \(AgentTool.allCases.map(\.shimName).joined(separator: ", ")).
                           Defaults to \(HookShim.defaultTool.shimName).
          --socket=<path>  the ingest socket. Defaults to
                           ~/Library/Application Support/coffee-bar/ingest.sock
          --help           this text.

        One environment variable is read, and all it changes is how long THIS
        process waits for its own answer:

          \(HookShim.totalTimeoutVariable)
                           how long the whole run may take, in seconds. Defaults
                           to \(HookShim.totalTimeout). Anything unparseable, zero, negative or
                           above \(HookShim.maximumTotalTimeout) falls back to that default, in silence.

        Exits 0 whatever happens, and writes nothing to standard output: an agent
        reads a hook's stdout as a decision, and a failing hook holds up the agent.
        When coffee-bar is not running the payload is dropped in silence.

        """

    /// Leaves without posting anything.
    ///
    /// Exit 64 (`EX_USAGE`) only when a HUMAN is at a terminal, matching
    /// `coffee-bar-probe`. Being run from a terminal is not hook mode, and a
    /// person who mistyped a flag deserves to be told. An agent gets 0
    /// regardless.
    private static func giveUp(_ message: String) -> Never {
        warn(message)
        if isatty(FileHandle.standardInput.fileDescriptor) == 1 {
            FileHandle.standardError.write(Data(usage.utf8))
            exit(64)
        }
        exit(0)
    }

    /// Posts the payload on standard input, and ends the process.
    public static func run(_ arguments: [String]) -> Never {
        var tool = HookShim.defaultTool
        var socketPath = HookShim.socketPath(inHome: FileManager.default.homeDirectoryForCurrentUser)

        for argument in arguments {
            switch argument {
            case "--help", "-h":
                FileHandle.standardError.write(Data(usage.utf8))
                exit(0)

            case let value where value.hasPrefix("--tool="):
                let name = String(value.dropFirst("--tool=".count))
                // Refused, never defaulted: see
                // `AgentTool.declared(byEndpoint:)`. A near miss filed under the
                // wrong tool drives the wrong state machine with nothing to show
                // for it.
                guard let declared = AgentTool.declared(byShimName: name) else {
                    giveUp("""
                        unknown --tool value "\(name)". Use one of \
                        \(AgentTool.allCases.map(\.shimName).joined(separator: ", ")). \
                        Nothing was posted.
                        """)
                }
                tool = declared

            case let value where value.hasPrefix("--socket="):
                socketPath = String(value.dropFirst("--socket=".count))

            default:
                giveUp("unknown argument \"\(argument)\". Nothing was posted.")
            }
        }

        // The deadline for the whole run, fixed before the first syscall that can
        // wait. `HookShim.resolvedTotalTimeout(from:)` holds the bounds of the
        // variable, and the reasons why reading one here is safe.
        let deadline = DispatchTime.now()
            + HookShim.resolvedTotalTimeout(from: ProcessInfo.processInfo.environment)

        guard let body = payload(until: deadline), !body.isEmpty else { exit(0) }

        // The listener applies its limit to headers and body together.
        let request = HookShim.request(posting: body, as: tool, process: ProcessAncestry.agent())
        guard request.count <= HookShim.maximumRequestBytes else {
            warn("event exceeds the size limit: 413")
            exit(0)
        }

        // Nobody there is silent by contract: a hook that complained on every
        // tool call would be worse than useless. A lost answer is silent too. The
        // event was written and may well have been stored, and saying so on every
        // slow tool call would train the user to ignore this channel.
        guard case .answered(let answer) = SocketExchange.send(
            request, to: socketPath, connectWithin: HookShim.connectTimeout,
            until: deadline, reading: .statusLine)
        else { exit(0) }

        let code = HookShim.statusCode(inResponse: answer)
        if !HookShim.isSuccess(code) {
            // The STATUS, never the payload. This diagnostic lands in the agent's
            // own log, which is the one place the listener's dropping cannot
            // reach.
            warn("coffee-bar refused the event: \(code.map(String.init) ?? "no HTTP answer")")
        }
        exit(0)
    }

    /// Reads the whole body within the same budget. An over-cap body is dropped,
    /// never posted in part. Its contents are never included in diagnostics.
    private static func payload(until deadline: DispatchTime) -> Data? {
        let input = FileHandle.standardInput.fileDescriptor
        let flags = fcntl(input, F_GETFL, 0)
        guard flags >= 0, fcntl(input, F_SETFL, flags | O_NONBLOCK) == 0 else { return nil }
        defer { _ = fcntl(input, F_SETFL, flags) }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while SocketExchange.ready(input, Int16(POLLIN), until: deadline) {
            let count = Darwin.read(input, &buffer, buffer.count)
            if count == 0 { return body }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return nil
            }
            if count > HookShim.maximumRequestBytes - body.count {
                warn("event exceeds the size limit: 413")
                return nil
            }
            body.append(contentsOf: buffer[0..<count])
        }
        return nil
    }
}
