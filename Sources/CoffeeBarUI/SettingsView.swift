// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI

/// The settings window: the pages at the left, one of them at the right.
///
/// The panel shows what happens now, and this window holds what is decided once. Every
/// control is bound to `ServingModel` and none keeps a copy, so there is nothing to apply
/// and nothing that a click on the wrong button could lose.
public struct SettingsView: View {
    /// As it opens the first time: every row of the longest page, Power, is in sight. macOS
    /// keeps what the user makes of it.
    public static let defaultSize = CGSize(width: 680, height: 700)
    static let leastSize = CGSize(width: 600, height: 400)
    static let sidebarWidth: CGFloat = 170

    @Bindable private var model: ServingModel
    private let availability: HelperAvailability

    /// Whether this build may register a helper is in its own signature, which cannot
    /// change while it runs. `RunningSignature` reads it once for all that ask.
    public init(model: ServingModel) {
        self.init(model: model, availability: PrivilegedHelperClient().availability())
    }

    init(model: ServingModel, availability: HelperAvailability) {
        self.model = model
        self.availability = availability
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: Self.sidebarWidth)
            Divider()
            SettingsPageView(model: model, availability: availability)
        }
        .frame(minWidth: Self.leastSize.width, idealWidth: Self.defaultSize.width, maxWidth: .infinity,
               minHeight: Self.leastSize.height, idealHeight: Self.defaultSize.height, maxHeight: .infinity)
        .background(HostWindowReader(onWindow: SettingsWindow.prepare))
        // On this window and not on the panel, which closes as soon as the user clicks
        // into the terminal that the page sends them to.
        .sheet(isPresented: Binding(get: { model.quickStartPending },
                                    // Closed without an answer is "Ask me later". Kept as an
                                    // answer, the page would never come back.
                                    set: { if !$0 { model.deferQuickStart() } })) {
            QuickStartView(model: model)
        }
        // The app is an accessory: no Dock icon, and its windows open behind the one in
        // front. It is a regular one while this window is open, and goes back afterwards.
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
        // Each page says how something stands, and the ticker is up to 30 seconds late.
        .onAppear { model.refresh() }
        .onChange(of: model.settingsPage) { model.refresh() }
        // Back from the terminal in which a command ran.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }

    private var sidebar: some View {
        List(selection: Binding(get: { Optional(model.settingsPage.inSidebar) },
                                set: { if let page = $0 { model.settingsPage = page } })) {
            ForEach(SettingsPage.sidebar, id: \.self) { group in
                Section { ForEach(group) { SidebarRow(page: $0, mark: model.mark(of: $0)) } }
            }
        }
        .listStyle(.sidebar)
    }
}

private struct SidebarRow: View {
    let page: SettingsPage
    let mark: SidebarMark

    var body: some View {
        HStack(spacing: 4) {
            Label(page.title, systemImage: page.symbol)
            Spacer(minLength: 0)
            if let left = mark.left { Text(left).font(.caption).foregroundStyle(.secondary) }
            if mark.needsAttention {
                // In the colour of the text: an accent is too faint on a light sidebar, and the
                // dot is there or it is not.
                Image(systemName: "circlebadge.fill")
                    .imageScale(.small)
                    .accessibilityLabel(SidebarMark.attention)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The page that is open, under its name.
struct SettingsPageView: View {
    @Bindable var model: ServingModel
    let availability: HelperAvailability

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if model.settingsPage == .byHand {
                    Button { model.settingsPage = .agents } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Back to \(SettingsPage.agents.title)")
                }
                Text(model.settingsPage.title).font(.title2).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            page
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var page: some View {
        switch model.settingsPage {
        case .general: GeneralPage(model: model)
        case .agents: AgentsPage(model: model)
        case .byHand: AgentsByHandPage(model: model)
        case .power: PowerPage(model: model, availability: availability)
        case .makeRoom: MakeRoomPage(model: model)
        case .tokens: if let tokens = model.tokens { TokensPage(tap: tokens) }
        }
    }
}

@MainActor
enum SettingsWindow {
    /// Two things that a `Settings` scene has no modifier for. Both were measured in the
    /// running app.
    ///
    /// It makes its window without `.resizable`, whatever the scene and its content say.
    /// And macOS opens it with the frame it had last, which for whoever updates is the
    /// 420 points of the window before this one.
    static func prepare(_ window: NSWindow) {
        window.styleMask.insert(.resizable)
        let now = window.contentRect(forFrameRect: window.frame).size, least = SettingsView.leastSize
        let size = NSSize(width: max(now.width, least.width), height: max(now.height, least.height))
        guard size != now else { return }
        let whole = window.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size
        window.setFrame(frame(from: window.frame, to: whole, on: window.screen?.visibleFrame), display: true)
    }

    /// It grows down and to the right, so the title bar stays where the user left it, unless
    /// that would take a part of it off the screen.
    static func frame(from old: NSRect, to size: NSSize, on screen: NSRect?) -> NSRect {
        var frame = NSRect(x: old.minX, y: old.maxY - size.height, width: size.width, height: size.height)
        if let screen {
            frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - size.width))
            frame.origin.y = min(screen.maxY - size.height, max(frame.minY, screen.minY))
        }
        return frame
    }
}

/// Hands over the window that its view is put in. `onAppear` is too early for that, and
/// `NSApp.keyWindow` can be another window.
private struct HostWindowReader: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { WindowAwareView(onWindow: onWindow) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowAwareView: NSView {
        private let onWindow: @MainActor (NSWindow) -> Void

        init(onWindow: @escaping @MainActor (NSWindow) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("WindowAwareView is never loaded from a nib") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow(window) }
        }
    }
}
