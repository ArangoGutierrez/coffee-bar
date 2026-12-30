// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The lines a user pastes so that an agent can ask coffee-bar for the Mac.
///
/// coffee-bar prints them and never writes them.
public enum ControlSnippet {
    public static let commandName = "coffeebar"

    /// Where the command still is after the next update, for an app whose
    /// programs are in `folder`.
    ///
    /// `nil` for an app that macOS runs from a path it made up. It does that with
    /// a download that was never moved, and the path is gone after a restart.
    public static func lastingPath(ofCommandIn folder: String) -> String? {
        guard !folder.components(separatedBy: "/").contains("AppTranslocation") else { return nil }
        return "\(lastingPath(folder))/\(commandName)"
    }

    /// Where something inside the app still is after the next update.
    ///
    /// Homebrew keeps each version in Cellar/<name>/<version>, and a link to the one in
    /// use at opt/<name>.
    public static func lastingPath(_ path: String) -> String {
        var parts = path.components(separatedBy: "/")
        if let cellar = parts.firstIndex(of: "Cellar"), parts.count > cellar + 3 {
            parts.remove(at: cellar + 2)
            parts[cellar] = "opt"
        }
        return parts.joined(separator: "/")
    }

    /// The plugin, as the settings of Claude Code and Codex name it.
    public static let pluginID = "coffee-bar@coffee-bar"

    /// Where Codex keeps the plugin once it is installed, beside its hook file.
    ///
    /// Its settings say so too, in a file that can hold secrets. This app does not
    /// open that one.
    public static let codexPluginFolder = "plugins/cache/coffee-bar/coffee-bar"

    /// The folders in which the plugin looks for the app, in its order.
    public static func pluginPlaces(home: String) -> [String] {
        ["/Applications", "/opt/homebrew/opt/coffee-bar", "/usr/local/opt/coffee-bar", "\(home)/Applications"]
    }

    /// The command of an app that is in one of those folders.
    public static func command(inPlace folder: String) -> String {
        "\(folder)/CoffeeBar.app/Contents/MacOS/\(commandName)"
    }

    /// The line that installs the plugin, for an app whose command is at `path`.
    /// `nil` where the plugin would not find it, and for a tool that has none.
    public static func pluginLine(for tool: AgentTool, command path: String, home: String) -> String? {
        guard pluginPlaces(home: home).map(command(inPlace:)).contains(path) else { return nil }
        switch tool {
        case .claudeCode: return "claude plugin install coffee-bar --marketplace ArangoGutierrez/coffee-bar"
        case .codex:
            return "codex plugin marketplace add ArangoGutierrez/coffee-bar && codex plugin add \(pluginID)"
        case .cursor, .activityBridge: return nil
        }
    }

    /// The line that switches the installed plugin on again. `nil` for a tool that has
    /// no command for it.
    public static func enableLine(for tool: AgentTool) -> String? {
        tool == .claudeCode ? "claude plugin enable \(pluginID)" : nil
    }

    /// The line that brings the newest version of the installed plugin.
    public static func updateLine(for tool: AgentTool) -> String? {
        switch tool {
        case .claudeCode: "claude plugin update \(pluginID)"
        case .codex: "codex plugin marketplace upgrade"
        case .cursor, .activityBridge: nil
        }
    }

    /// Where the lines of this tool go.
    public static func place(for tool: AgentTool) -> String? {
        switch tool {
        case .claudeCode: return "Claude Code, the tools only: run this in a terminal."
        case .codex: return "Codex: add this to ~/.codex/config.toml."
        case .cursor: return "Cursor: merge this into ~/.cursor/mcp.json."
        case .activityBridge: return nil
        }
    }

    /// The lines that give this tool the MCP server of the command at `path`.
    public static func lines(for tool: AgentTool, command path: String) -> String? {
        switch tool {
        case .claudeCode:
            let quoted = "'" + path.replacing("'", with: #"'\''"#) + "'"
            return "claude mcp add --scope user coffee-bar -- \(quoted) mcp"
        case .codex:
            let quoted = "\"" + path.replacing(#"\"#, with: #"\\"#).replacing("\"", with: #"\""#) + "\""
            return """
                [mcp_servers.coffee-bar]
                command = \(quoted)
                args = ["mcp"]
                """
        case .cursor:
            let entry: [String: Any] = ["mcpServers": ["coffee-bar": ["command": path, "args": ["mcp"]]]]
            return (try? JSONSerialization.data(withJSONObject: entry,
                                                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
                .map { String(decoding: $0, as: UTF8.self) }
        case .activityBridge: return nil
        }
    }
}
