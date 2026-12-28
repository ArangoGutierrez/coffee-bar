// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore

/// What coffee-bar knows about one agent.
struct AgentState {
    /// What became of its tokens. `unknown` where nothing counts them at all.
    enum Count: Equatable { case unknown, off, notReported, nothingYet, last(String) }

    /// What its settings say, or `nil` without any.
    var hooks: HookHealthStatus?
    /// Whether anything came from it since the app started.
    var isHeard = false
    var count = Count.unknown
    /// The line that installs the plugin. `nil` where the plugin would not find
    /// this app, and for a tool that has none.
    var command: String?
}

/// One line of "Your agents": how it stands with an agent, and the one thing to do
/// next.
struct AgentRow: Equatable {
    enum Mark {
        case connected, waiting, off, problem

        var spoken: String {
            switch self {
            case .connected: "Connected"
            case .waiting: "Waiting"
            case .off: "Not set up"
            case .problem: "Needs attention"
            }
        }
        var symbol: String {
            switch self {
            case .connected: "checkmark.circle.fill"
            case .waiting: "clock"
            case .off: "circle"
            case .problem: "exclamationmark.circle"
            }
        }
    }

    enum Action: Equatable {
        /// A command for a terminal, shown and copied.
        case run(String)
        case copyHooks
        case details
    }

    let tool: AgentTool
    let mark: Mark
    let line: String
    let action: Action?
}

extension AgentRow {
    init(_ tool: AgentTool, _ state: AgentState) {
        if state.hooks == .strandedPlugin {
            self.init(tool: tool, mark: .problem, line: """
                The plugin is installed and does not find coffee-bar. Move CoffeeBar.app to Applications.
                """, action: nil)
        } else if case .missing(let events)? = state.hooks, events.count < HookHealth.requiredEvents(for: tool)?.count ?? 0 {
            self = Self.incomplete(tool, state)
        } else if state.isHeard || state.hooks == .wired {
            self = Self.setUp(tool, state)
        } else {
            self = Self.notSetUp(tool, state)
        }
    }

    private static func notSetUp(_ tool: AgentTool, _ state: AgentState) -> AgentRow {
        if tool == .cursor {
            return AgentRow(tool: tool, mark: .off, line: "Copy the hooks into ~/.cursor/hooks.json. \(noTokens)",
                            action: .copyHooks)
        }
        guard let command = state.command else {
            return AgentRow(tool: tool, mark: .off, line: """
                Move CoffeeBar.app to Applications, where the plugin looks for it. Then one command connects this agent.
                """, action: nil)
        }
        let line = tool == .codex
            ? "Run this in a terminal and start a new session. Type /hooks there, and trust those of coffee-bar."
            : "Run this in a terminal, then start a new session."
        return AgentRow(tool: tool, mark: .off, line: line, action: .run(command))
    }

    private static func incomplete(_ tool: AgentTool, _ state: AgentState) -> AgentRow {
        let start = "Some of the hooks are missing. "
        if tool == .cursor {
            return AgentRow(tool: tool, mark: .problem, line: start + "Copy them again into ~/.cursor/hooks.json.",
                            action: .copyHooks)
        }
        guard let command = state.command else {
            return AgentRow(tool: tool, mark: .problem, line: start + "Copy them again, under Set up by hand.",
                            action: nil)
        }
        return AgentRow(tool: tool, mark: .problem,
                        line: start + "This command brings them all. Then take the pasted ones out.",
                        action: .run(command))
    }

    private static func setUp(_ tool: AgentTool, _ state: AgentState) -> AgentRow {
        let mark = state.isHeard ? Mark.connected : .waiting
        let start = state.isHeard ? "Connected" : "Set up"
        if tool != .cursor, state.count == .notReported {
            let line = start + ", but its tokens are not counted. "
            guard let command = state.command else {
                return AgentRow(tool: tool, mark: mark, line: line + "For that, move CoffeeBar.app to Applications first.",
                                action: nil)
            }
            return AgentRow(tool: tool, mark: mark, line: line + "Run this in a terminal, then take the pasted hooks out.",
                            action: .run(command))
        }
        guard state.isHeard else {
            return AgentRow(tool: tool, mark: mark, line: start + ", and waiting for a session." + newSession(tool),
                            action: nil)
        }
        guard tool != .cursor else {
            return AgentRow(tool: tool, mark: mark, line: "\(start). \(noTokens)", action: nil)
        }
        switch state.count {
        case .last(let time):
            return AgentRow(tool: tool, mark: mark, line: "\(start). The last count came \(time).", action: .details)
        case .nothingYet:
            return AgentRow(tool: tool, mark: mark, line: "\(start). No tokens counted yet.", action: nil)
        case .off:
            return AgentRow(tool: tool, mark: mark, line: "\(start). Counting tokens is switched off.", action: nil)
        case .unknown, .notReported:
            return AgentRow(tool: tool, mark: mark, line: "\(start).", action: nil)
        }
    }

    /// A tool reads its hooks when a session starts.
    private static func newSession(_ tool: AgentTool) -> String {
        switch tool {
        case .claudeCode: " One that was open before does not report, so start a new one."
        case .codex: " Start a new one, type /hooks, and trust those of coffee-bar."
        case .cursor, .activityBridge: ""
        }
    }

    private static let noTokens = "Cursor does not report its tokens on this Mac."
}
