// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Foundation

/// The words the app uses about tokens.
enum TokenText {

    // MARK: - What went wrong

    static let anotherCopyCounts = """
        Another copy of coffee-bar counts the tokens. This one counts none until that copy quits.
        """
    static let folderNotUsable = """
        coffee-bar cannot use its folder, ~/Library/Application Support/coffee-bar, so no \
        tokens are counted. It keeps trying.
        """
    static let socketNotOpen = """
        The socket for the token counts of Claude Code is not open, so they are not counted. \
        coffee-bar keeps trying.
        """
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
        are lost when coffee-bar quits. Delete all token counts, on the Tokens page in Settings, removes the file.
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
            return isCounting ? "No tokens counted yet." : "Nothing is being counted."
        }
        let count = short(summary.total) + (summary.total == 1 ? " token" : " tokens")
        return summary.cacheReadShare.map { "\(count) · cache read \(percent($0 * 100))" } ?? count
    }

    static func whyNothingIsCounted(isOn: Bool, isCounting: Bool, hasNotices: Bool) -> String? {
        if !isOn { return switchedOff }
        if isCounting || hasNotices { return nil }
        return "No agent reports its tokens to coffee-bar. The Agents page has what to do."
    }

    /// The gauge measures the whole Mac, so this never says that anybody used it.
    static func batteryLine(_ summary: TokenSummary) -> String? {
        summary.batteryPercent > 0
            ? "Battery used while working: \(percent(summary.batteryPercent))" : nil
    }

    /// The way from the panel to the page of the tokens.
    static func foot(today count: Int, isOn: Bool) -> String {
        (count == 0 ? "No" : short(count)) + (count == 1 ? " token" : " tokens") + " today"
            + (isOn ? "" : ", not counting")
    }

    /// What the panel shows of a warning. The page has the rest.
    static func firstSentence(of warning: String) -> String {
        warning.range(of: ". ").map { String(warning[..<$0.lowerBound]) + "." } ?? warning
    }

    /// Beside a total, which would look like one that goes on.
    static let switchedOff = "Counting tokens is switched off."

    // MARK: - The details

    static func repositoryRows(_ summary: TokenSummary) -> [TokenRow] {
        let shared = summary.sharedBatteryPercent
        return summary.repositories.map(row) + (shared > 0
            ? [TokenRow(name: "Several, or unknown", tokens: "", battery: percent(shared))] : [])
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
                            battery: "", isCount: text != nil)
        }
        return [count(.claudeCode, claudeIsCounted), count(.codex, codexIsCounted),
                TokenRow(name: name(of: .cursor), tokens: "not reported locally", battery: "", isCount: false)]
    }

    static let batteryNote = """
        The battery is what the whole Mac lost while an agent worked, screen included. 100% is \
        one full charge, so several days can add up to more.
        """

    static func deleteQuestion(isCounting: Bool) -> String {
        """
        This deletes the counts of the last 90 days, the battery beside them and every file \
        that was set aside. It cannot be undone.\(isCounting ? " Counting goes on." : "")
        """
    }
    static let notExported = "The file could not be written."

    // MARK: - Settings

    static let whatIsKept = """
        A count per day, tool, model and repository, kept on this Mac for 90 days. As soon as \
        one tool is counted, also what the battery lost while an agent worked in a repository, \
        for every agent that coffee-bar follows. No prompt, no answer, no account and no \
        session is kept.
        """

    static let ownRequests = """
        Claude Code also makes requests of its own: for a title, for the prompt it suggests, and to compact a session. \
        Its plugin does not see them, nor a request that you stop, so they are not counted. In a short session \
        they can be half of the tokens. \
        For a full count, see Set up by hand, on the Agents page.
        """

    static func offersClaudeLines(_ wiring: TapWiring) -> Bool {
        switch wiring {
        case .notWired, .incomplete, .ownUnreadable: true
        case .wired, .foreign, .managed, .unreadable: false
        }
    }

    /// `last` is when telemetry came. `pluginCounts` is whether the plugin reports the
    /// requests whatever the telemetry does.
    static func claudeState(_ wiring: TapWiring, last: String?, isOn: Bool, pluginCounts: Bool) -> String {
        let end = !isOn ? switchedOff : pluginCounts ? "The plugin still counts."
            : "Its plugin would count here all the same. See the Agents page."
        let ifOff = isOn ? "" : " \(switchedOff)"
        switch wiring {
        case .notWired:
            return """
                The telemetry of Claude Code also has the requests of its own that the plugin \
                does not see. To send it here, copy these lines into ~/.claude/settings.json. \
                If the file exists already, put the env block inside the braces that are there. If \
                it has an env block too, add the lines to that one, in place of any with the same name.\(ifOff)
                """
        case .wired:
            guard isOn else { return "The lines are in place. \(switchedOff)" }
            guard let last else {
                return """
                    The lines are in place, and nothing has come from them yet. Claude Code reads \
                    them when a session starts, and sends its counts once a minute.
                    """
            }
            return "Claude Code sends its telemetry here. It last came \(last)."
        case .incomplete(let names):
            return """
                The lines in ~/.claude/settings.json are not complete, so no telemetry comes. \
                Missing or different: \(list(names)). Copy them again.\(ifOff)
                """
        case .foreign(let names):
            return """
                Claude Code sends telemetry to somewhere else (\(list(names))). It can send it to \
                one place only, so coffee-bar leaves that alone. \(end)
                """
        case .managed(let names):
            return """
                Your organisation decides about the telemetry of Claude Code (\(list(names))). \
                Lines of yours would change nothing. \(end)
                """
        case .unreadable(let name):
            return """
                \(name.isEmpty ? "A settings file" : name) could not be read, so coffee-bar cannot \
                tell where Claude Code sends telemetry. \(end)
                """
        case .ownUnreadable:
            return """
                ~/.claude/settings.json could not be read, so coffee-bar cannot tell whether \
                Claude Code sends its counts here. If you have just pasted the lines, check that \
                the file has one pair of outer braces and one env block, with a comma between \
                two lines.\(ifOff)
                """
        }
    }

    /// For "The last count came …". The app runs for days, so a time alone could
    /// be anybody's.
    static func time(of date: Date, now: Date, zone: TimeZone, locale: Locale = .current) -> String {
        let time = "at " + ClockTime.text(date, locale: locale, timeZone: zone)
        guard Day(date, in: zone) != Day(now, in: zone) else { return time }
        var day = Date.FormatStyle(locale: locale, timeZone: zone).day().month(.abbreviated)
        day.timeZone = zone
        return "on \(date.formatted(day)) " + time
    }

    private static func list(_ names: [String]) -> String { names.joined(separator: ", ") }
}

/// One line of a list: a name and what is known about it.
struct TokenRow: Equatable {
    let name: String
    /// Empty where nothing is known. An empty place is not a zero.
    let tokens: String
    let battery: String
    /// `false` where `tokens` says in words why there is no number.
    var isCount = true

    /// Two bare numbers say nothing to somebody who hears them.
    var spoken: String {
        ([name] + (tokens.isEmpty ? [] : [isCount ? "\(tokens) tokens" : tokens])
            + (battery.isEmpty ? [] : ["\(battery) of the battery"])).joined(separator: ", ")
    }
}

extension TokenPeriod {
    var title: String { self == .today ? "Today" : "\(length) days" }
}
