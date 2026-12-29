// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import AppKit
import Foundation
import CoffeeBarCore
import CoffeeBarPower

// `import AppKit` is explicit for `NSApplication.shared.terminate`, and
// `import Foundation` for `Bundle.main.infoDictionary`. Do not rely on SwiftUI
// re-exporting either.

public struct MenuBarLabel: View {
    let isServing: Bool
    /// Whether the panel offers something that waits for a click.
    let hasOffer: Bool

    public init(isServing: Bool, hasOffer: Bool) {
        self.isServing = isServing
        self.hasOffer = hasOffer
    }

    public var body: some View {
        if let glyph = MenuBarGlyphs.image(
            named: isServing ? "coffee-bar-servingTemplate" : "coffee-bar-idleTemplate", hasDot: hasOffer) {
            Image(nsImage: glyph)
        } else {
            Image(systemName: isServing ? "cup.and.saucer.fill" : "cup.and.saucer")
        }
    }
}

public struct PanelView: View {
    @Bindable var model: ServingModel

    // Read here rather than inside BrandPalette so the palette stays a pure
    // value type that a test can call without an Environment.
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    // Not a `SettingsLink`, which opens the same window but lets no code run on the click:
    // the panel has to close and the app has to come to the front (issue #63).
    @Environment(\.openSettings) private var openSettings

    // Dismisses the panel this view is rendered in. `MenuBarExtra(.window)`
    // presents it, so the request goes through the Environment. `close()` and
    // `orderOut(nil)` on the window were measured: both close it, and neither tells
    // SwiftUI, which owns it and means to show it again.
    @Environment(\.dismiss) private var dismiss

    /// Whether a button for lid-closed mode was clicked since the panel opened. The answer
    /// to a click in the window is not for this surface.
    @State private var helperWasAskedHere = false

    private func brand(_ role: ColorRole) -> Color {
        BrandPalette.color(role, scheme: colorScheme, contrast: colorSchemeContrast)
    }

    public init(model: ServingModel) {
        self.model = model
    }

    /// The line that answers "which build is this?".
    ///
    /// A `static func` taking the dictionary, rather than a sentence built
    /// inline in `body`, for the reason stated all through this file: M1 design
    /// §5.4 forbids asserting on rendered AppKit text, so a string composed in
    /// `body` is a string no check reads. Taking `info` as a parameter instead
    /// of reading `Bundle.main` here is what lets a check reach this without
    /// rendering the view or living inside an app bundle. It is asserted in
    /// `PanelVersionLine_test.swift`.
    ///
    /// The stamp itself is not interpreted here. `display(from:)` on
    /// `AppVersion` owns the rule that an unusable stamp reports `unknown`, so
    /// this never invents a version and never draws a blank tail.
    ///
    /// That prose names the call WITHOUT its parentheses on purpose. The
    /// acceptance script mutates every call to `display` on `AppVersion` in
    /// this file and rejects a mutation wider than 6 diff lines. A second
    /// mention written in the shape of a call spends that budget on a comment,
    /// which compiles to nothing and so proves nothing.
    ///
    /// `nonisolated` is LOAD-BEARING, and no local run catches it.
    ///
    /// SwiftUICore declares the protocol as
    /// `@preconcurrency @_Concurrency.MainActor public protocol View`, so a
    /// conforming type infers main-actor isolation for its members, this static
    /// one included. A swift-testing `@Test` function is nonisolated, so calling
    /// it from one is "call to main actor-isolated static method
    /// 'versionLine(from:)' in a synchronous nonisolated context" — a hard
    /// error, and exactly how this first shipped RED to CI.
    ///
    /// The two toolchains disagree, and the `@preconcurrency` half is why. It
    /// compiled on Swift 6.3.3 locally and failed on the macos-15 runner's
    /// 6.1.2. Which later rule relaxes the inference is NOT diagnosed here; only
    /// the split itself is measured. The repo pins no toolchain, so a green
    /// local suite is not evidence for this line — treat CI as the authority.
    ///
    /// The keyword is right on the merits, not a workaround for the test: this
    /// takes a dictionary, returns a String, and touches no main-actor state, so
    /// it has no business holding the main actor. Annotating the tests
    /// `@MainActor` would have hidden the property rather than fixed it.
    ///
    /// - Parameter info: a bundle info dictionary, or `nil` when running
    ///   outside a bundle.
    nonisolated static func versionLine(from info: [String: Any]?) -> String {
        "Version " + AppVersion.display(from: info)
    }

    /// The licence and warranty position, as one line for the panel.
    ///
    /// Composed here rather than inline in `body` for the reason
    /// `versionLine(from:)` gives: a sentence built in the view is a sentence no
    /// check can read. `PanelLegalLine_test` pins the licence name to the
    /// `LICENSE` file the repository actually ships.
    ///
    /// A `func` and not a `let`, for the reason `versionLine(from:)` documents
    /// above: `nonisolated` here is load-bearing and no local run catches a
    /// mistake. That form is the only one in this codebase measured to compile
    /// on both the local toolchain and the macos-15 runner's.
    nonisolated static func legalLine() -> String { "Apache-2.0 · no warranty" }

    /// Where the line points. The published terms page, not the repository.
    ///
    /// Force-unwrapped because the string is a literal checked by a test in the
    /// same commit: `theLegalLinkPointsAtThePublishedTermsPage` fails before a
    /// bad URL could ever reach a build.
    nonisolated static func legalURL() -> URL {
        URL(string: "https://arangogutierrez.github.io/coffee-bar/terms.html")!
    }

    /// 260 until 0.3.1. A session needs its name and its time on one line.
    nonisolated static let width: CGFloat = 300

    /// What is held and why, then what needs the user, then the agents. What is decided once
    /// is in the settings window.
    ///
    /// No sentence is composed here. A sentence in a view is one that no test reads.
    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            status

            // Three positions and not a switch, bound to what the user asked for and not to
            // what is held: a switch would move by itself as agents come and go, and the click
            // that moved it back would leave Auto for good.
            Picker("Keep the Mac awake", selection: $model.intent) {
                Text(ServingModel.label(for: .stop)).tag(UserIntent.stop)
                Text(ServingModel.label(for: .auto)).tag(UserIntent.auto)
                Text(ServingModel.label(for: .serve)).tag(UserIntent.serve)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            // Here and not on the whole panel: `.tint` reaches everything inside, and roast
            // stands for the hold alone (assets/art/README.md).
            .tint(brand(.state))

            // All of them. One that is not shown because another is worse is found out later.
            ForEach(model.notices) { notice in
                PanelNoticeRow(notice: notice) { showSettings(on: $0) }
            }

            if let room = model.room { RoomOfferView(room: room) }

            SessionListView(sessions: model.panelSessions)

            let requests = model.leaseRows
            if !requests.isEmpty || model.requestsPaused != nil {
                LeaseRowsView(rows: requests, paused: model.requestsPaused,
                              revoke: { model.revokeLease($0) }, allow: { model.allowRequests() })
            }

            if let left = model.lidHoldLeft {
                LidHoldSection(model: model, left: left) { helperWasAskedHere = true }
            }
            // Outside of that section, which is gone once the mode is.
            if helperWasAskedHere, !model.helperIsBusy, let line = model.helperLine { Caption(line) }

            if let label = model.endManualHoldLabel {
                Button(label) { model.endManualHold() }
            } else if model.offersManualHold {
                Button(ServingModel.startManualHoldLabel) { model.startManualHold() }
            }

            if let line = model.newerVersionLine {
                HStack {
                    Caption(line)
                    Spacer()
                    Button("Show") { showSettings(on: .general) }
                        .controlSize(.small)
                        .accessibilityLabel("Show \(SettingsPage.general.title) in Settings")
                }
            }

            Divider()

            foot

            // The running version is on every surface, so that a report can name it, and this is
            // the only way from the app to its terms: the disk image reaches people who never
            // saw the repository.
            HStack(spacing: 4) {
                Text(PanelView.versionLine(from: Bundle.main.infoDictionary) + " ·").truncationMode(.middle)
                Link(PanelView.legalLine(), destination: PanelView.legalURL()).fixedSize()
            }
            .lineLimit(1)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: Self.width)
        // What the user sees is of now. The ticker is not here: this view exists only while the
        // panel is open.
        .onAppear { model.refresh() }
        .onDisappear { helperWasAskedHere = false }
    }

    /// The cup changes its shape with its colour, and the words beside it say the same.
    private var status: some View {
        let status = model.panelStatus
        let cup = ServingModel.indicator(isServing: status.isAwake)
        return HStack(spacing: 10) {
            Image(systemName: cup.symbolName)
                .font(.title2)
                .foregroundStyle(brand(cup.role))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(status.headline).font(.headline)
                Caption(status.why)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var foot: some View {
        let battery = PanelBattery(model.reading)
        return HStack(spacing: 12) {
            Label(battery.text, systemImage: battery.symbol)
                .foregroundStyle(.secondary)
                // The tokens beside it can break, and this cannot.
                .fixedSize()
                .help(battery.spoken)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(battery.spoken)
            if let tokens = model.tokens?.foot {
                Button { showSettings(on: .tokens) } label: {
                    // Next to "Battery unknown" it is too long for one line, and its end is news.
                    Text(tokens).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.secondary)
                }
                    .help("Show the counts in Settings")
            }
            Spacer(minLength: 0)
            Button { showSettings() } label: { FootSymbol(name: "gearshape") }
                .keyboardShortcut(",")
                .help("Settings")
                .accessibilityLabel("Settings")
            Button { NSApplication.shared.terminate(nil) } label: { FootSymbol(name: "power") }
                .keyboardShortcut("q")
                .help("Quit coffee-bar")
                .accessibilityLabel("Quit coffee-bar")
        }
        .buttonStyle(.plain)
        .font(.caption)
    }

    /// Opens the settings window, or brings it to the front, on a page or where it was.
    private func showSettings(on page: SettingsPage? = nil) {
        if let page { model.settingsPage = page }
        // This panel does not close by itself when a window opens.
        dismiss()
        // An accessory app is not active, so its window opens behind the others. The window
        // cannot help itself: `SettingsView.onAppear` runs once for each window, and not
        // again for one that is already open somewhere behind.
        NSApp.setActivationPolicy(.regular)
        openSettings()
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// The gear and the power symbol. Each stands alone, without a word that says what it is, so
/// it is as bright as the headline and larger than the grey words in the same line.
struct FootSymbol: View {
    let name: String

    /// 15 % over the 10 points of the caption beside it.
    nonisolated static let size: CGFloat = 11.5

    var body: some View {
        Image(systemName: name).font(.system(size: Self.size))
            // A plain button takes a click only where something is drawn, and a gear has a hole.
            .contentShape(Rectangle())
    }
}
