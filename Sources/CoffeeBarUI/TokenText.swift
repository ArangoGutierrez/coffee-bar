// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Foundation

/// The words the app uses about tokens.
enum TokenText {

    // MARK: - What went wrong

    static let anotherCopyCounts = """
        Another copy of coffee-bar receives the token counts of Claude Code. This one counts \
        none until that copy quits.
        """
    static let socketNotOpen = """
        The socket for the token counts of Claude Code is not open, so they are not counted. \
        coffee-bar keeps trying.
        """
    static func portTaken(_ port: UInt16) -> String {
        """
        Port \(port) is taken by another program, so Codex tokens are not counted. Choose \
        another port in Preferences and copy the lines again.
        """
    }
    static func portNotOpen(_ port: UInt16) -> String {
        "Port \(port) could not be opened, so Codex tokens are not counted. coffee-bar keeps trying."
    }
    static func notUnderstood(_ tool: AgentTool) -> String {
        """
        \(name(of: tool)) reports tokens in a way this version of coffee-bar does not know. \
        Some are not counted.
        """
    }
    static func startedOver(kept name: String) -> String {
        """
        The saved token counts could not be read, so counting started again. The old file is \
        kept as \(name).
        """
    }
    static let fileInTheWay = """
        The saved token counts could not be read, and the file could not be moved. New counts \
        are lost when coffee-bar quits. Delete all, in Details, removes the file.
        """
    static let notSaved = """
        The token counts could not be saved. Counting goes on, and coffee-bar tries again \
        every minute.
        """
    static let notDeleted = """
        The token counts could not be deleted. They are still in \
        ~/Library/Application Support/coffee-bar.
        """

    static func name(of tool: AgentTool) -> String {
        switch tool {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .activityBridge: "Another agent"
        }
    }

    // MARK: - Numbers

    static func short(_ count: Int) -> String {
        // The limits are where the shorter form would round up to a thousand.
        let steps: [(limit: Int, unit: Double, format: String)] = [
            (999_995_000, 1e9, "%.2f B"), (999_950, 1e6, "%.2f M"), (1_000, 1e3, "%.1f K"),
        ]
        guard let step = steps.first(where: { count >= $0.limit }) else { return String(count) }
        return String(format: step.format, Double(count) / step.unit)
    }

    static func percent(_ percent: Double) -> String {
        percent > 0 && percent < 1 ? "<1%" : "\(Int(percent.rounded()))%"
    }

    // MARK: - The panel

    static func headline(_ summary: TokenSummary, isCounting: Bool) -> String {
        guard summary.total > 0 else {
            return isCounting ? "No tokens counted yet." : "Nothing is being counted. Preferences says why."
        }
        let count = short(summary.total) + (summary.total == 1 ? " token" : " tokens")
        return summary.cacheReadShare.map { "\(count) · cache read \(percent($0 * 100))" } ?? count
    }

    /// The gauge measures the whole Mac, so this never says that anybody used it.
    static func batteryLine(_ summary: TokenSummary) -> String? {
        summary.batteryPercent > 0
            ? "Battery used while working: \(percent(summary.batteryPercent))" : nil
    }

    static func panelRows(_ summary: TokenSummary) -> [TokenRow] {
        summary.repositories.prefix(3).map(row)
            + (summary.tokens[.codex].map { [TokenRow(name: "Codex, all", tokens: short($0), battery: "")] } ?? [])
    }

    // MARK: - The details

    static func repositoryRows(_ summary: TokenSummary) -> [TokenRow] {
        let shared = summary.sharedBatteryPercent
        return summary.repositories.map(row) + (shared > 0
            ? [TokenRow(name: "Several at the same time", tokens: "", battery: percent(shared))] : [])
    }

    private static func row(_ repository: TokenSummary.Repository) -> TokenRow {
        TokenRow(name: repository.name ?? "Unknown repository",
                 tokens: repository.tokens > 0 ? short(repository.tokens) : "",
                 battery: repository.batteryPercent > 0 ? percent(repository.batteryPercent) : "")
    }

    /// Whole numbers, because this is where they are compared with what a tool
    /// printed.
    static func toolRows(_ summary: TokenSummary, claudeIsCounted: Bool, codexIsCounted: Bool,
                         locale: Locale = .current) -> [TokenRow] {
        func count(_ tool: AgentTool, _ isCounted: Bool) -> TokenRow {
            let text = summary.tokens[tool]?.formatted(.number.locale(locale))
            return TokenRow(name: name(of: tool), tokens: text ?? (isCounted ? "none yet" : "not counted"),
                            battery: "")
        }
        return [count(.claudeCode, claudeIsCounted), count(.codex, codexIsCounted),
                TokenRow(name: name(of: .cursor), tokens: "not reported locally", battery: "")]
    }

    static let batteryNote = """
        The battery is what the whole Mac lost while an agent worked, screen included. Codex \
        does not say which repository it works in.
        """

    static let deleteQuestion = """
        This deletes the counts of the last 90 days, the battery beside them and every file \
        that was set aside. It cannot be undone. Counting goes on.
        """
    static let notExported = "The file could not be written."

    // MARK: - Preferences

    static let whatIsKept = """
        A count per day, tool, model and repository, kept on this Mac for 90 days. No prompt, \
        no answer, no account and no session is kept.
        """

    static func offersClaudeLines(_ wiring: TapWiring) -> Bool {
        switch wiring {
        case .notWired, .incomplete: true
        case .wired, .foreign, .managed, .unreadable: false
        }
    }

    static func claudeState(_ wiring: TapWiring, lastCounted: String?) -> String {
        switch wiring {
        case .notWired:
            return """
                Claude Code does not send its counts here. Copy these lines into \
                ~/.claude/settings.json. If the file has an env block already, add them to it.
                """
        case .wired:
            guard let lastCounted else {
                return """
                    The lines are in place. No count has arrived yet: Claude Code reads them when \
                    a session starts, and sends its counts once a minute.
                    """
            }
            return "Claude Code sends its counts here. The last count came at \(lastCounted)."
        case .incomplete(let names):
            return """
                The lines in ~/.claude/settings.json are not complete, so tokens are not counted. \
                Missing or different: \(list(names)). Copy them again.
                """
        case .foreign(let names):
            return """
                Claude Code sends telemetry to somewhere else (\(list(names))). It can send it to \
                one place only, so coffee-bar leaves that alone and its tokens are not counted.
                """
        case .managed(let names):
            return """
                Your organisation decides about the telemetry of Claude Code (\(list(names))). \
                Lines of yours would change nothing, so its tokens are not counted.
                """
        case .unreadable(let name):
            return """
                \(name.isEmpty ? "A settings file" : name) could not be read, so coffee-bar cannot \
                tell where Claude Code sends telemetry. Its tokens are not counted.
                """
        }
    }

    private static func list(_ names: [String]) -> String { names.joined(separator: ", ") }

    static let codexNote = """
        Codex sends these numbers to OpenAI. With the lines this switch shows, it sends them \
        here instead. Codex cannot use a socket, so the switch opens a port that only this Mac \
        can reach, for requests that carry the secret in the lines.
        """
    static let codexOffNote = """
        Turning the switch off closes the port and discards the secret. Take the lines out of \
        ~/.codex/config.toml then.
        """
    static let portRange = "Choose a port from 1024 to 65535."
    static let cursorNote = "Cursor does not report its tokens on this Mac."

    /// `nil` where a notice says it already.
    static func codexState(_ state: TokenIntake.State, port: UInt16, lastCounted: String?) -> String? {
        switch state {
        case .closed, .failed:
            return nil
        case .opening:
            return "Opening port \(port)."
        case .open:
            guard let lastCounted else {
                return """
                    Port \(port) is open. No count has arrived yet: copy these lines into \
                    ~/.codex/config.toml and start a new session.
                    """
            }
            return "Codex sends its counts here. The last count came at \(lastCounted)."
        }
    }
}

/// One line of a list: a name and what is known about it.
struct TokenRow: Equatable {
    let name: String
    /// Empty where nothing is known. An empty place is not a zero.
    let tokens: String
    let battery: String

    /// Two bare numbers say nothing to somebody who hears them.
    var spoken: String {
        ([name] + (tokens.isEmpty ? [] : ["\(tokens) tokens"])
            + (battery.isEmpty ? [] : ["\(battery) of the battery"])).joined(separator: ", ")
    }
}

extension TokenPeriod {
    var title: String { self == .today ? "Today" : "\(length) days" }
}
