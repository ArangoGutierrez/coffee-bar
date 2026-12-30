// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import CoffeeBarTestSupport
import Foundation
import Testing
@testable import CoffeeBarUI

// What a view says is a value on the model and is tested there. What is left is whether
// the view draws that value and whether a button does what it says, and SwiftUI answers
// neither in a test: a hosted view has no children to ask. So this reads the source.
//
// Comments are out, so prose about a control counts for nothing. And each part is held
// with the conditions it hangs on, because `if false { … }` around a control leaves its
// name in the file.

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// The client that asks for root. In two parts, because
/// `noTestCanMakeTheSuiteRegisterTheHelperForReal` reads this file too, and to it the call
/// in one piece is a test that arms the real helper.
private let realClient = "PrivilegedHelperClient" + "()"

/// A file of the app, without comments and with every run of spaces as one.
private func code(of file: String) throws -> String {
    let folder = file == "main.swift" ? "CoffeeBarApp" : "CoffeeBarUI"
    return swiftCodeWithoutComments(try String(
        contentsOf: packageRoot.appending(path: "Sources/\(folder)/\(file)"), encoding: .utf8))
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

private func files(naming needle: String) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: packageRoot.appending(path: "Sources/CoffeeBarUI").path)
        .filter { $0.hasSuffix(".swift") }.sorted()
        .filter { try code(of: $0).contains(needle) }
}

/// The source of one view, its parts, and for each the conditions it may hang on.
private struct Wiring: CustomTestStringConvertible {
    let view: String
    let file: String
    let parts: [(code: String, only: [String])]

    var testDescription: String { view }

    init(_ view: String, _ file: String, _ parts: [(String, [String])]) {
        (self.view, self.file, self.parts) = (view, file, parts)
    }

    func source() throws -> String {
        try #require(braceBlock(after: "struct \(view)", in: code(of: file)), "\(file) has no \(view)").block
    }
}

// MARK: - The settings window

private let settings: [Wiring] = [
    Wiring("SettingsView: View", "SettingsView.swift", [
        ("sidebar.frame(width: Self.sidebarWidth)", []),
        ("SettingsPageView(model: model, availability: availability)", []),
        ("SidebarRow(page: $0, mark: model.mark(of: $0))", []),
        ("HostWindowReader(onWindow: SettingsWindow.prepare)", []),
        (".sheet(isPresented: Binding(get: { model.quickStartPending }", []),
        ("QuickStartView(model: model)", []),
        ("model.deferQuickStart()", ["if !$0"]),
        // An app without a Dock icon opens its windows behind the others and gets no keys.
        (".onAppear { NSApp.setActivationPolicy(.regular) NSApp.activate(ignoringOtherApps: true) }", []),
        (".onDisappear { NSApp.setActivationPolicy(.accessory) }", []),
        // What every page shows is of now: when the window opens, when another page does, and
        // when the user is back from the terminal in which a command ran.
        (".onAppear { model.refresh() }", []),
        (".onChange(of: model.settingsPage) { model.refresh() }", []),
        ("NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }", []),
    ]),
    Wiring("SidebarRow: View", "SettingsView.swift", [
        ("Label(page.title, systemImage: page.symbol)", []),
        ("Text(left)", ["if let left = mark.left"]),
        (".accessibilityLabel(SidebarMark.attention)", ["if mark.needsAttention"]),
    ]),
    Wiring("SettingsPageView: View", "SettingsView.swift", [
        ("Text(model.settingsPage.title)", []),
        ("model.settingsPage = .agents", ["if model.settingsPage == .byHand"]),
        ("case .general: GeneralPage(model: model)", ["switch model.settingsPage"]),
        ("case .agents: AgentsPage(model: model)", ["switch model.settingsPage"]),
        ("case .byHand: AgentsByHandPage(model: model)", ["switch model.settingsPage"]),
        ("case .power: PowerPage(model: model, availability: availability)", ["switch model.settingsPage"]),
        ("case .makeRoom: MakeRoomPage(model: model)", ["switch model.settingsPage"]),
        ("TokensPage(tap: tokens)", ["switch model.settingsPage", "if let tokens = model.tokens"]),
    ]),
    Wiring("SettingsForm", "SettingRow.swift", [
        ("MoreAboutThis(lines: more)", ["if !more.isEmpty"]),
    ]),
    Wiring("MoreAboutThis: View", "SettingRow.swift", [
        ("ForEach(lines, id: \\.self) { Caption($0).textSelection(.enabled) }", []),
        (".onDisappear { isOpen = false }", []),
    ]),
    Wiring("GeneralPage: View", "GeneralPage.swift", [
        // The one switch that leaves something on the disk says so beside it.
        ("Toggle(isOn: $model.launchAtLogin) { Text(SettingText.login) Text(SettingText.loginNote) }", []),
        ("Button(\"Check now\") { Task { await model.checkForUpdates() } }", []),
        ("model.updateStatusLine", []),
        ("model.lastUpdateCheckLine", []),
        // A period that nobody can see is a hidden duration.
        ("SettingText.updatesNote", []),
        ("PanelView.versionLine(from: Bundle.main.infoDictionary)", []),
        // A bare link is blue, and nothing else in this app is.
        ("Link(\"Terms\", destination: PanelView.legalURL()).buttonStyle(.bordered)", []),
        ("SettingsForm(more: [ServingModel.launchAtLoginNote, UpdateCheck.intervalNote])", []),
    ]),
    Wiring("AgentsPage: View", "AgentsPage.swift", [
        ("YourAgents(model: model, openCounts: { model.settingsPage = .tokens })", []),
        ("Button { model.settingsPage = .byHand }", []),
        ("SettingsForm(more: more)", []),
        ("[AgentText.intro, AgentText.whatThePluginIs] "
            + "+ (model.tokens?.missesOwnRequests == true ? [TokenText.ownRequests] : [])", []),
    ]),
    Wiring("YourAgents: View", "YourAgents.swift", [
        // Whoever runs the command lets this happen, so it is not in the fold.
        ("Caption(AgentText.whatTheCommandDoes)", []),
        ("ForEach(model.agentRows(folder: folder, home: home), id: \\.tool)", []),
        ("copied = nil", []),
    ]),
    Wiring("AgentRowView: View", "YourAgents.swift", [
        (".accessibilityLabel(row.spokenName)", []),
        ("Text(verbatim: command)", ["if case .run(let command) = row.action"]),
        ("Button(title.shown) { act() }.accessibilityLabel(title.spoken)",
         ["if row.action != .details || openCounts != nil, "
             + "let title = row.buttonTitle(isCopied: copied == row.tool)"]),
        ("case .run(let command): copy(command)", ["switch row.action"]),
        ("case .copyHooks: HookSnippet.json(for: row.tool).map(copy)", ["switch row.action"]),
        ("case .details: openCounts?()", ["switch row.action"]),
        ("CopyLines.copy(text, to: .general) copied = row.tool", []),
    ]),
    Wiring("AgentsByHandPage: View", "AgentsPage.swift", [
        ("Caption(ServingModel.agentToolsLabel)", []),
        ("Caption(advisory)", ["if let advisory = model.hookAdvisory"]),
        ("Caption(advice)", ["if let advice = model.interruptAdvice"]),
        // Over the list that the advice is about, so no tool gets advice without its lines.
        ("ForEach(AgentTool.hookTools, id: \\.self)", []),
        ("get: { model.advises(tool) }, set: { model.setAdvises($0, for: tool) }", []),
        ("HookSnippet.json(for: tool)", []),
        ("HookHealthReader.defaultURL(for: tool)", []),
        ("AgentSetup()", []),
        ("ClaudeTelemetry(tap: tokens)", ["if let tokens = model.tokens"]),
    ]),
    Wiring("PowerPage: View", "PowerPage.swift", [
        ("Picker(selection: $model.holdDisplayAwake)", []),
        ("Text(ServingModel.displayLabel(for: false)).tag(false) "
            + "Text(ServingModel.displayLabel(for: true)).tag(true)", []),
        ("FloorSlider(model: model)", []),
        ("Toggle(isOn: $model.sleepsAtFloor) { Text(SettingText.floorSleep) Text(SettingText.floorSleepNote) }", []),
        // The floor ends lid-closed mode, so both are here, each under its name.
        ("Section(SettingText.lidClosed) { LidClosedRows(model: model, availability: availability, probe: probe) }", []),
        ("Section(SettingText.batteryAndScreen) { ", []),
        ("probe = ServingModel.probePath(besideExecutable: Bundle.main.executableURL)", []),
        ("SettingsForm(more: [model.lidClosedSummary(probeAt: probe, holdingFor: model.holdInForce, "
            + "availability: availability), ServingModel.floorSleepNote, ServingModel.powerScopeNote]", []),
    ]),
    Wiring("LidClosedRows: View", "LidClosedRows.swift", [
        ("model.lidBlock(availability, probeAt: probe)", []),
        ("Text(block.headline)", []),
        ("ProgressView().controlSize(.small)", ["if model.helperIsBusy"]),
        ("LidHoldBar(left: left)", ["if let left = model.lidHoldLeft"]),
        ("Caption(explanation)", ["if let explanation = block.explanation"]),
        ("button(primary)", ["if block.primary != nil || block.canEnd", "if let primary = block.primary"]),
        ("Button(\"End\") { Task { await model.askHelper { await model.endLidHold() } } }",
         ["if block.primary != nil || block.canEnd", "if block.canEnd"]),
        // Both of them. Two orders at once would leave the answer to chance.
        ("} .disabled(model.helperIsBusy) } if let line", ["if block.primary != nil || block.canEnd"]),
        ("Caption(line)", ["if let line = model.helperLine ?? model.lidHoldEnded"]),
        ("AdvisoryRow(line: advisory).textSelection(.enabled)",
         ["if let advisory = model.staleHelperAdvisory(probeAt: probe, availability: availability)"]),
        ("case .restart: Button(model.restartLidHoldLabel) { Task { await model.askHelper { "
            + "await model.restartLidHold { await \(realClient).arm(seconds: model.holdInForce)",
         ["switch primary"]),
        ("case .arm: Button(availability.buttonTitle) { Task { await model.askHelper { "
            + "await model.startLidHold { await \(realClient).arm(seconds: model.holdInForce)",
         ["switch primary"]),
        ("case .copyCommand(let command): Button(availability.buttonTitle) { CopyLines.copy(command, to: .general) "
            + "Task { await model.askHelper { ServingModel.copiedNote(command)",
         ["switch primary"]),
        ("get: { model.holdInForce }, set: { model.lidClosedHoldSeconds = $0 }", []),
        ("ForEach(model.holdChoices, id: \\.self) { Text(ServingModel.holdLabel(for: $0)).tag($0) }", []),
        ("Button(ServingModel.removeHelperLabel) { Task { await model.askHelper { "
            + "await model.removeRegisteredHelper().statusLine } } } .disabled(model.helperIsBusy)",
         ["if model.registeredHelperIsActive"]),
    ]),
    Wiring("MakeRoomPage: View", "MakeRoomPage.swift", [
        ("Toggle(isOn: $model.quietEverythingElse) { "
            + "Text(ServingModel.quietOthersLabel) Text(ServingModel.quietOthersCaption) }", []),
        ("ListedAppsView(room: room)", ["if let room = model.room"]),
    ]),
    Wiring("TokensPage: View", "TokensPage.swift", [
        ("Toggle(isOn: Binding(get: { tap.isOn }, set: { tap.setOn($0) })) { "
            + "Text(SettingText.countTokens) Text(SettingText.countTokensNote) }", []),
        ("ForEach(tap.notices, id: \\.self) { AdvisoryRow(line: $0) }", []),
        ("TokenText.headline(summary, isCounting: tap.isCounting)", []),
        ("TokenText.whyNothingIsCounted(isOn: tap.isOn, isCounting: tap.isCounting, "
            + "hasNotices: !tap.notices.isEmpty)", []),
        ("Caption(battery)", ["if let battery = TokenText.batteryLine(summary)"]),
        ("TokenText.toolRows(summary, claudeIsCounted: tap.isCounted(.claudeCode), "
            + "codexIsCounted: tap.isCounted(.codex))", []),
        ("ForEach(repositories, id: \\.name)", ["if !repositories.isEmpty"]),
        ("Button(\"Export CSV…\", action: export)", []),
        ("DeleteTokensButton(tap: tap)", []),
        ("SettingsForm(more: [TokenText.whatIsKept, TokenText.batteryNote] "
            + "+ (tap.missesOwnRequests ? [TokenText.ownRequests] : []))", []),
    ]),
    Wiring("DeleteTokensButton: View", "TokensPage.swift", [
        (".disabled(!tap.canDelete)", []),
        ("Button(\"Delete all\", role: .destructive) { tap.deleteAll() }", []),
        ("Text(TokenText.deleteQuestion(isCounting: tap.isCounting))", []),
    ]),
]

// MARK: - The panel and the first run

private let panel: [Wiring] = [
    Wiring("PanelView: View", "PanelView.swift", [
        ("VStack(alignment: .leading, spacing: 12) { status Picker(", []),
        ("ServingModel.indicator(isServing: model.isAwake)", []),
        ("Text(status.headline)", []),
        ("Caption(status.why)", []),
        ("Picker(\"Keep the Mac awake\", selection: $model.intent)", []),
        ("PanelNoticeRow(notice: notice) { showSettings(on: $0) }", []),
        ("RoomOfferView(room: room)", ["if let room = model.room"]),
        ("SessionListView(sessions: model.panelSessions)", []),
        ("LeaseRowsView(rows: requests, paused: model.requestsPaused, revoke: { model.revokeLease($0) }, "
            + "allow: { model.allowRequests() })", ["if !requests.isEmpty || model.requestsPaused != nil"]),
        ("LidHoldSection(model: model, left: left) { helperWasAskedHere = true }",
         ["if let left = model.lidHoldLeft"]),
        // The answer to a click in the window is not for the panel.
        ("{ Caption(line) } if let label",
         []),
        ("if helperWasAskedHere, !model.helperIsBusy, let line = model.helperLine", []),
        (".onDisappear { helperWasAskedHere = false }", []),
        ("Button(label) { model.endManualHold() }", ["if let label = model.endManualHoldLabel"]),
        ("Button(ServingModel.startManualHoldLabel) { model.startManualHold() }",
         ["else if model.offersManualHold"]),
        ("Button(\"Show\") { showSettings(on: .general) }", ["if let line = model.newerVersionLine"]),
        ("Divider() foot", []),
        ("PanelView.versionLine(from: Bundle.main.infoDictionary)", []),
        ("Link(PanelView.legalLine(), destination: PanelView.legalURL())", []),
        (".onAppear { model.refresh() }", []),
        ("PanelBattery(model.reading)", []),
        ("Label(battery.text, systemImage: battery.symbol) .foregroundStyle(.secondary) .fixedSize()", []),
        // Not on the whole foot: the two symbols in it have the colour of the headline.
        (".accessibilityLabel(\"Quit coffee-bar\") } .buttonStyle(.plain) .font(.caption) }", []),
        (".accessibilityLabel(battery.spoken)", []),
        // "not counting" is at its end, so the line may break and nothing is cut off.
        ("Button { showSettings(on: .tokens) } label: { Text(tokens).lineLimit(2)"
            + ".fixedSize(horizontal: false, vertical: true) .foregroundStyle(.secondary)", ["if let tokens = model.tokens?.foot"]),
        ("Button { showSettings() } label: { FootSymbol(name: \"gearshape\") } .keyboardShortcut(\",\") "
            + ".help(\"Settings\") .accessibilityLabel(\"Settings\")", []),
        ("Button { NSApplication.shared.terminate(nil) } label: { FootSymbol(name: \"power\") } "
            + ".keyboardShortcut(\"q\") .help(\"Quit coffee-bar\") .accessibilityLabel(\"Quit coffee-bar\")", []),
        // In this order. macOS lets an accessory app take the front only once it is a regular
        // one, and the panel would lie over the window it has opened.
        ("if let page { model.settingsPage = page } dismiss() NSApp.setActivationPolicy(.regular) "
            + "openSettings() NSApp.activate(ignoringOtherApps: true)", []),
    ]),
    Wiring("FootSymbol: View", "PanelView.swift", [
        ("Image(systemName: name).font(.system(size: Self.size)) .contentShape(Rectangle())", []),
    ]),
    Wiring("PanelNoticeRow: View", "PanelNoticeRow.swift", [
        ("AdvisoryRow(line: notice.line).textSelection(.enabled)", []),
        ("Button(\"Show\") { show(page) }", ["if let page = notice.page"]),
    ]),
    Wiring("SessionListView: View", "SessionListView.swift", [
        ("Caption(PanelSession.none)", ["if sessions.isEmpty"]),
        ("ScrollView(.vertical)", ["else"]),
        ("ForEach(SessionRow.Group.allCases, id: \\.self)", ["else"]),
        ("ForEach(rows, content: PanelSessionRow.init)", ["else", "if !rows.isEmpty"]),
        // Without the second, the panel takes every missing point out of the list.
        (".frame(maxHeight: Self.maximumHeight) .fixedSize(horizontal: false, vertical: true)", ["else"]),
    ]),
    Wiring("PanelSessionRow: View", "SessionListView.swift", [
        // A folder has the name that somebody else gave it, and `Text` reads Markdown.
        ("Text(verbatim: row.drawnName)", []),
        ("Caption(below)", ["if let below = row.below"]),
        ("Caption(hold)", ["if let hold = row.hold"]),
        ("Text(verbatim: row.right)", []),
        ("[row.spoken, row.hold].compactMap { $0 }", []),
    ]),
    Wiring("LidHoldSection: View", "LidHoldView.swift", [
        ("LidHoldBar(left: left)", []),
        ("Button(model.restartLidHoldLabel) { clicked() Task { await model.askHelper { "
            + "await model.restartLidHold { await \(realClient).arm(seconds: model.holdInForce)", []),
        ("Button(\"End\") { clicked() Task { await model.askHelper { await model.endLidHold() } } }", []),
        (".disabled(model.helperIsBusy)", []),
    ]),
    Wiring("QuickStartView: View", "QuickStartView.swift", [
        ("Text(ServingModel.quickStartIntro)", []),
        ("YourAgents(model: model)", []),
        ("Caption(model.floorSentence)", []),
        // Below the page and not in it, so that they do not scroll away.
        ("} Divider() HStack { Button(ServingModel.quickStartDeferLabel) { model.deferQuickStart() }", []),
        ("Button(ServingModel.quickStartFinishLabel) { model.completeQuickStart() }", []),
    ]),
]

@Test(arguments: settings + panel)
private func everyPartIsDrawnAndDoesWhatItSays(wiring: Wiring) throws {
    let source = try wiring.source()
    for part in wiring.parts {
        #expect(conditions(around: part.code, in: source) == part.only, "\(wiring.view): \(part.code)")
    }
}

@Test func thePanelHasItsPartsInTheOrderOfTheDesign() throws {
    let source = try #require(panel.first).source()
    var last = source.startIndex
    for part in ["{ status", "Picker(", "ForEach(model.notices)", "RoomOfferView(", "SessionListView(", "LeaseRowsView(",
                 "LidHoldSection(", "model.endManualHoldLabel", "model.newerVersionLine", "Divider() foot",
                 "PanelView.versionLine(", "PanelView.legalLine()"] {
        let next = try #require(source.range(of: part), "\(part) is not in the panel").lowerBound
        #expect(last < next, "\(part) is above what it should be under")
        last = next
    }
}

// MARK: - What no view does

@Test func aSettingHasOnePlace() throws {
    let places: KeyValuePairs = [
        "$model.intent": ["PanelView.swift"],
        "$model.holdDisplayAwake": ["PowerPage.swift"],
        "$model.sleepsAtFloor": ["PowerPage.swift"],
        "FloorSlider(model: model)": ["PowerPage.swift"],
        "model.lidClosedHoldSeconds = ": ["LidClosedRows.swift"],
        "$model.quietEverythingElse": ["MakeRoomPage.swift"],
        "$model.launchAtLogin": ["GeneralPage.swift"],
        "tap.setOn(": ["TokensPage.swift"],
        // Arming asks for root, so it is where the explanation is. The panel can only go on
        // with what somebody armed there, or end it.
        "await model.startLidHold": ["LidClosedRows.swift"],
        "await model.removeRegisteredHelper": ["LidClosedRows.swift"],
        "\(realClient).arm(": ["LidClosedRows.swift", "LidHoldView.swift"],
    ]
    for (setting, files) in places {
        #expect(try CoffeeBarUITests.files(naming: setting) == files, "\(setting)")
    }
}

@Test func noViewGoesAroundTheModel() throws {
    for file in Set((settings + panel).map(\.file)).union(["AgentSetup.swift", "CopyLines.swift"]).sorted() {
        let code = try code(of: file)
        // What asks the network, and when, is decided in one place.
        for word in ["URLSession", "URLRequest", "PublishedManifestFetcher", "checkForUpdatesIfDue"] {
            #expect(!code.contains(word), "\(file): \(word)")
        }
        // The app writes to no settings file of an agent. It copies, and the user pastes.
        for word in forbiddenWriteCalls where !(file == "TokensPage.swift" && word == "write(") {
            #expect(!code.contains(word), "\(file): \(word)")
        }
        // One reader of the version, and one place that says what an odd stamp means.
        #expect(!code.contains("CFBundleShortVersionString"), "\(file)")
        // A value corrected in two places is corrected by two rules.
        #expect(!code.contains("BatteryFloor."), "\(file)")
        // The selector is a string: it compiles on every macOS and works on some.
        #expect(!code.contains("SettingsLink") && !code.contains("showSettingsWindow"), "\(file)")
        // Sentences about updates come from `UpdateCheck`.
        for word in ["once a day", "up to date", "Last checked"] where file != "SettingRow.swift" {
            #expect(!code.contains(word), "\(file): \(word)")
        }
    }
    // The counts go where the user says in the panel that saves files.
    #expect(try files(naming: ".write(to:").contains("TokensPage.swift"))
}

@Test func theAppChecksForUpdatesWhenItStartsAndNotWhenTheWindowOpens() throws {
    #expect(try code(of: "main.swift").contains("checkForUpdatesIfDue()"))
}

@Test func theAppOpensTheWindowForTheFirstRun() throws {
    let main = try code(of: "main.swift")
    #expect(main.contains("Settings { SettingsView(model: model) } .defaultSize(SettingsView.defaultSize)"))
    #expect(main.contains("@Environment(\\.openSettings)"))
    // Without `initial` it waits for a change that never comes, and asks nobody. Without the
    // guard it opens the window again when the first run is over.
    #expect(main.contains(".onChange(of: model.quickStartPending, initial: true) { "
        + "guard model.quickStartPending else { return } model.settingsPage = .agents openSettings() }"))
}

@Test func whatTheGuidesSayToClickIsInTheWindow() throws {
    let byHand = try #require(settings.first { $0.view.hasPrefix("AgentsByHandPage") }).source()
    #expect(byHand.contains("Button(\"Copy hook snippet\") { guard let snippet = HookSnippet.json(for: tool)"))
    for page in ["docs/QUICKSTART.md", "site/install.html"] {
        let text = try String(contentsOf: packageRoot.appending(path: page), encoding: .utf8)
        for name in [SettingsPage.agents.title, SettingsPage.byHand.title, "Copy hook snippet"] {
            #expect(text.contains(name), "\(page) does not name \(name)")
        }
    }
    for tool in AgentTool.hookTools { #expect(HookSnippet.json(for: tool) != nil, "\(tool)") }
}

// MARK: - The reader itself

@Test func theReaderNamesWhatAPartHangsOn() {
    // Named bug this catches: a guard that is green over `if false { … }`.
    let view = """
        var body: some View {
            VStack { Text("a") ; if false { Text("b") } else if x { HStack { Text("c") } } else { Text("d") } }
            switch page { case .one: Group { Text("e") } }
            Text("f")
        }
        """
    let expected: KeyValuePairs = ["a": [], "b": ["if false"], "c": ["else if x"], "d": ["else"],
                                   "e": ["switch page"], "f": []]
    for (text, conditions) in expected {
        #expect(CoffeeBarTestSupport.conditions(around: "Text(\"\(text)\")", in: view) == conditions, "\(text)")
    }
    #expect(conditions(around: "Text(\"g\")", in: view) == nil)
}
