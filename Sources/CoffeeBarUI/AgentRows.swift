// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore

/// What coffee-bar knows about one agent.
struct AgentState {
    /// What became of its tokens. `unknown` where nothing counts them at all.
    enum Count: Equatable {
        case unknown, off, notReported
        case none(since: Start)
        /// A turn went by, and nothing was said about its requests.
        case missedATurn
        case last(String)
    }
    /// What nothing was counted since.
    enum Start { case launch, setUp }

    var setUp = AgentSetUp()
    /// Whether anything came from it since the app started, or since its set-up
    /// changed.
    var isHeard = false
    var count = Count.unknown
    /// Whether there are counts of it, from whenever.
    var hasCounts = false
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
            case .off: "Not connected"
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

    /// The mark and the name in one, so that nobody hears a state without its agent.
    var spokenName: String { "\(TokenText.name(of: tool)), \(mark.spoken)" }

    /// What its button says. A list of buttons, read aloud, has no rows, so there each
    /// names its agent.
    func buttonTitle(isCopied: Bool) -> (shown: String, spoken: String)? {
        let what: String
        switch action {
        case .run: what = "command"
        case .copyHooks: what = "hooks"
        case .details: return ("Details…", "Details of the tokens of \(TokenText.name(of: tool))")
        case nil: return nil
        }
        return isCopied ? ("Copied", "Copied the \(what) for \(TokenText.name(of: tool))")
            : ("Copy \(what)", "Copy the \(what) for \(TokenText.name(of: tool))")
    }
}

extension AgentRow {
    init(_ tool: AgentTool, _ state: AgentState) {
        let setUp = state.setUp
        if setUp.isBroken {
            self.init(tool: tool, mark: .problem, line: """
                \(Self.file(of: tool)) could not be read, so coffee-bar cannot tell how it stands with this agent. \
                Check that it is valid JSON.
                """, action: nil)
        } else if setUp.plugin == .stranded, setUp.ownHooks != .all {
            self.init(tool: tool, mark: .problem, line: """
                The plugin is installed and does not find coffee-bar. Move CoffeeBar.app to Applications.
                """, action: nil)
        } else if setUp.ownHooks == .some, setUp.plugin != .on {
            self = Self.incomplete(tool, state)
        } else if setUp.plugin == .on || setUp.ownHooks == .all || state.isHeard {
            self = Self.setUp(tool, state)
        } else {
            self = Self.notSetUp(tool, state)
        }
    }

    // MARK: - The states

    private static func notSetUp(_ tool: AgentTool, _ state: AgentState) -> AgentRow {
        if tool == .cursor {
            return AgentRow(tool: tool, mark: .off, line: """
                Copy the hooks into ~/.cursor/hooks.json, or merge them into the file that is there. \(noTokens)
                """, action: .copyHooks)
        }
        guard let command = state.command else {
            return AgentRow(tool: tool, mark: .off, line: """
                Move CoffeeBar.app to Applications, where the plugin looks for it. Then one command connects this agent.
                """, action: nil)
        }
        if state.setUp.plugin == .off, let enable = ControlSnippet.enableLine(for: tool) {
            return AgentRow(tool: tool, mark: .off, line: "The plugin is installed and switched off. \(run(tool))",
                            action: .run(enable))
        }
        return AgentRow(tool: tool, mark: .off, line: run(tool), action: .run(command))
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
        return AgentRow(tool: tool, mark: .problem, line: "\(start)\(run(tool)) \(thenTakeOut(tool))",
                        action: .run(command))
    }

    private static func setUp(_ tool: AgentTool, _ state: AgentState) -> AgentRow {
        let mark = state.isHeard ? Mark.connected : .waiting
        let start = state.isHeard ? "Connected" : "Set up"
        let hasOwn = state.setUp.ownHooks != .none
        func row(_ sentences: String?..., action: Action? = nil) -> AgentRow {
            AgentRow(tool: tool, mark: mark, line: sentences.compactMap { $0 }.joined(separator: " "), action: action)
        }

        guard tool != .cursor else {
            return state.isHeard ? row("\(start).", noTokens) : row("\(start), and waiting for a session.")
        }
        if state.count == .notReported {
            let line = start + ", but its tokens are not counted."
            guard let command = state.command, state.setUp.plugin != .stranded else {
                return row(line, "For that, move CoffeeBar.app to Applications first.")
            }
            return row(line, run(tool), hasOwn ? thenTakeOut(tool) : nil, action: .run(command))
        }
        let both = hasOwn && state.setUp.plugin == .on
        let isOff = state.count == .off ? TokenText.switchedOff : nil
        guard state.isHeard else {
            return row("\(start), and waiting for a session.", newSession(tool), both ? thenTakeOut(tool) : nil,
                       // Codex keeps that switch in a file that this app does not open.
                       tool == .codex && state.setUp.plugin == .on
                           ? "If this stays, type /plugins and check that coffee-bar is on." : nil,
                       isOff)
        }
        let takeOut = both ? takeOut(tool) : nil
        switch state.count {
        case .last(let time):
            return row("\(start). The last count came \(time).", takeOut, action: .details)
        case .none(let since):
            let line = since == .launch ? "No count since coffee-bar started." : "No count since its set-up changed."
            return row("\(start).", line, takeOut, action: state.hasCounts ? .details : nil)
        case .missedATurn:
            let line = "\(start), but a turn ended without a count.", name = TokenText.name(of: tool)
            guard state.setUp.plugin == .on, let update = ControlSnippet.updateLine(for: tool) else {
                return row(line, "Update \(name), and copy its hooks again, under Set up by hand.")
            }
            return row(line, run(tool), both ? thenTakeOut(tool) : nil, "If that does not help, update \(name).",
                       action: .run(update))
        case .off, .unknown, .notReported:
            return row("\(start).", isOff, takeOut)
        }
    }

    // MARK: - What to do

    private static func file(of tool: AgentTool) -> String { "~/" + (HookHealth.settingsPath(for: tool) ?? "") }

    /// For the command below the line. A tool reads its hooks when a session starts,
    /// and Codex runs none that was not trusted.
    private static func run(_ tool: AgentTool) -> String {
        "Run this in a terminal and start a new session."
            + (tool == .codex ? " Type /hooks there, and trust those of coffee-bar." : "")
    }

    private static func newSession(_ tool: AgentTool) -> String? {
        switch tool {
        case .claudeCode: "One that was open before does not report, so start a new one."
        case .codex: "Start a new one, type /hooks, and trust those of coffee-bar."
        case .cursor, .activityBridge: nil
        }
    }

    /// After the steps that connect the plugin, and never before: until then the
    /// pasted hooks are the only ones that report.
    private static func thenTakeOut(_ tool: AgentTool) -> String {
        "Then take the pasted hooks out of \(file(of: tool))."
    }

    private static func takeOut(_ tool: AgentTool) -> String {
        tool == .codex
            ? """
                The plugin brings the hooks too: type /hooks and trust those of coffee-bar, then take the pasted ones \
                out of \(file(of: tool)).
                """
            : "The plugin brings the hooks too, so take the pasted ones out of \(file(of: tool))."
    }

    private static let noTokens = "Cursor does not report its tokens on this Mac."
}
