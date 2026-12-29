// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore

/// A warning in the panel. The settings window marks its page.
struct PanelNotice: Equatable, Identifiable {
    let id: String
    let line: String
    /// Where the rest of it stands, with what to do. A warning without a page is whole.
    let page: SettingsPage?
}

extension ServingModel {
    /// What needs the user, most urgent first: power, agents, the count.
    var notices: [PanelNotice] {
        var out: [PanelNotice] = []
        func add(_ id: String, _ line: String?, _ page: SettingsPage? = nil) {
            if let line { out.append(PanelNotice(id: id, line: line, page: page)) }
        }
        // The status names the floor already. This says what became of a click.
        if cancelledServe != nil { add("refused", suppressionAdvisory) }
        add("lid", lidHoldEnded)
        add("sleep", sleepRequestError.map { "Sleep safety: \($0)" })
        add("helper", staleHelperPanelAdvisory, .lidClosed)
        add("listening", ingestAdvisory)
        for tool in AgentTool.hookTools where advises(tool) {
            guard let (line, page) = hookHealths[tool].flatMap({ agentNotice(tool, $0) }) else { continue }
            add("agent-\(tool.rawValue)", line, page)
        }
        for (index, line) in (tokens?.notices ?? []).enumerated() {
            add("tokens-\(index)", TokenText.firstSentence(of: line), .tokens)
        }
        return out
    }

    var pagesWithNotice: Set<SettingsPage> { Set(notices.compactMap(\.page)) }

    private func agentNotice(_ tool: AgentTool, _ status: HookHealthStatus) -> (String, SettingsPage)? {
        let name = TokenText.name(of: tool), setUp = setUp(of: tool)
        switch status {
        case .wired:
            return nil
        case .strandedPlugin:
            return ("The plugin in \(name) does not find coffee-bar.", .agents)
        case .missing, .unreadable:
            if setUp.isBroken { return ("The settings of \(name) cannot be read.", .byHand) }
            if setUp.ownHooks == .some { return ("Some hooks for \(name) are missing.", .byHand) }
            // It has them somewhere else, in the settings of a project for example, and the
            // page says that it is connected.
            if isHeard(tool) { return nil }
            // "Not connected" would be too much: they may be in a project that sends nothing yet.
            // One command on that page is the way, and not the hooks.
            return (setUp.plugin == .off ? "The plugin in \(name) is switched off." : "coffee-bar found no hooks for \(name).",
                    .agents)
        }
    }
}
