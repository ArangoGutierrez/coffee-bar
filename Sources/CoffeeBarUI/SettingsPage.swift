// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

/// A page of the settings window.
public enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
    case general, agents, byHand, power, lidClosed, makeRoom, tokens

    /// The groups of the sidebar, from the top.
    static let sidebar: [[SettingsPage]] = [[.general, .agents], [.power, .lidClosed, .makeRoom], [.tokens]]

    /// The page itself, because the sidebar selects by it.
    public var id: Self { self }

    /// The page that the sidebar marks while this one is open.
    var inSidebar: SettingsPage { self == .byHand ? .agents : self }

    var title: String {
        switch self {
        case .general: "General"
        case .agents: "Agents"
        case .byHand: AgentText.byHand
        case .power: "Power"
        case .lidClosed: "Lid closed"
        case .makeRoom: "Make room"
        case .tokens: "Tokens"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .agents: "terminal"
        case .byHand: "doc.on.clipboard"
        case .power: "bolt"
        case .lidClosed: "laptopcomputer"
        case .makeRoom: "square.stack.3d.up"
        case .tokens: "chart.bar"
        }
    }
}

/// What the sidebar has at the right of a page.
struct SidebarMark: Equatable {
    static let attention = "Needs attention"

    /// The time left of what the page is about.
    let left: String?
    let needsAttention: Bool
}

extension ServingModel {
    /// From the list that the panel shows, so the two cannot disagree.
    func mark(of page: SettingsPage) -> SidebarMark {
        SidebarMark(left: page == .lidClosed ? lidHoldLeft?.short : nil,
                    needsAttention: pagesWithNotice.contains { $0.inSidebar == page }
                        || (page == .general && newerVersion != nil))
    }
}
