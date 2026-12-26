// swift-tools-version: 6.0
// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "coffee-bar",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "coffee-bar-probe", targets: ["CoffeeBarProbe"]),
        .executable(name: "coffee-bar", targets: ["CoffeeBarApp"]),
        // The name is part of the contract, not a detail: `HookHealth`
        // recognises a wired hook by matching it in the user's settings file,
        // and `docs/QUICKSTART.md` prints it. Renaming it stops every hook the
        // user has already wired being recognised as coffee-bar's.
        .executable(name: "coffeebar-hook", targets: ["CoffeeBarShim"]),
        // What an agent runs to ask for the Mac. The name is in the user's
        // settings too, for the reason above.
        .executable(name: "coffeebar", targets: ["CoffeeBarCommand"]),
        .library(name: "CoffeeBarCore", targets: ["CoffeeBarCore"]),
    ],
    targets: [
        .target(name: "CoffeeBarCore", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "CoffeeBarPower", dependencies: ["CoffeeBarCore"],
                swiftSettings: [.swiftLanguageMode(.v6)]),
        // The listener and the HTTP framing. Depends on CoffeeBarCore only:
        // ingest produces sessions, it does not decide what they mean.
        .target(name: "CoffeeBarIngest", dependencies: ["CoffeeBarCore"],
                swiftSettings: [.swiftLanguageMode(.v6)]),
        // The model, the panel and the glyphs live in a library rather than in
        // the executable: SwiftPM treats an executable target's `main.swift` as
        // top-level code, which a test target cannot import.
        .target(name: "CoffeeBarUI", dependencies: ["CoffeeBarPower", "CoffeeBarIngest"],
                swiftSettings: [.swiftLanguageMode(.v6)]),
        .executableTarget(name: "CoffeeBarProbe", dependencies: ["CoffeeBarPower"],
                          swiftSettings: [.swiftLanguageMode(.v6)]),
        .executableTarget(name: "CoffeeBarApp", dependencies: ["CoffeeBarUI"],
                          swiftSettings: [.swiftLanguageMode(.v6)]),
        // What an agent runs to talk to the app: the hook, the command, and the
        // exchange over the socket under them. Depends on CoffeeBarCore ONLY, and adds no
        // third-party dependency: a hook runs on every tool call, so process
        // start-up is the dominant cost against the handoff's 50 ms budget. It
        // uses raw POSIX calls rather than Network.framework for the same reason.
        .target(name: "CoffeeBarClient", dependencies: ["CoffeeBarCore"],
                swiftSettings: [.swiftLanguageMode(.v6)]),
        .executableTarget(name: "CoffeeBarShim", dependencies: ["CoffeeBarClient"],
                          swiftSettings: [.swiftLanguageMode(.v6)]),
        .executableTarget(name: "CoffeeBarCommand", dependencies: ["CoffeeBarClient"],
                          swiftSettings: [.swiftLanguageMode(.v6)]),
        // A demoter a check can SIGKILL. `ProcGovernor` is the first thing here
        // that touches a pid it does not own, and the demotion outlives whatever
        // applied it, so the crash-recovery criterion needs a real second
        // process running the real governor. A SIGKILL cannot be caught, so that
        // process cannot be this one.
        //
        // Deliberately a target and NOT a product: `scripts/build-app.sh` builds
        // `--product coffee-bar`, so this never reaches a release.
        .executableTarget(name: "CoffeeBarGovernorHarness", dependencies: ["CoffeeBarPower"],
                          swiftSettings: [.swiftLanguageMode(.v6)]),
        // Test scaffolding shared across test targets, and NOT a product.
        //
        // It holds the comment-stripping Swift lexer that several guards read
        // source through. That lexer was declared inside
        // `Tests/CoffeeBarUITests/AppLayerBoundary_test.swift`, so only
        // `CoffeeBarUITests` could reach it: `PolicyDocumentClaims_test.swift`
        // re-implemented a cruder `commentFragments` and said so, and
        // `DocsClaims_test.swift` went without and let a control named only in
        // a comment satisfy a presence guard. A second and third copy would
        // make issue #54's detect-and-refuse fix apply twice or silently miss.
        //
        // A plain `.target`, because SwiftPM refuses a test target as a
        // dependency and would compile a test target's `@Test` functions into
        // every bundle that took it. Under `Tests/` rather than `Sources/`
        // because it is scaffolding that must never ship — no product names it,
        // and `scripts/build-app.sh` builds `--product coffee-bar`.
        .target(name: "CoffeeBarTestSupport", path: "Tests/CoffeeBarTestSupport",
                swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(name: "CoffeeBarCoreTests",
                    dependencies: ["CoffeeBarCore", "CoffeeBarTestSupport"],
                    swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(name: "CoffeeBarPowerTests", dependencies: ["CoffeeBarPower"],
                    swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(name: "CoffeeBarUITests",
                    dependencies: ["CoffeeBarUI", "CoffeeBarTestSupport"],
                    swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(name: "CoffeeBarIngestTests", dependencies: ["CoffeeBarIngest"],
                    swiftSettings: [.swiftLanguageMode(.v6)]),
        // CoffeeBarPower too: what the hook says about a process is compared in the
        // app with what that target reads.
        .testTarget(name: "CoffeeBarClientTests", dependencies: ["CoffeeBarClient", "CoffeeBarPower"],
                    swiftSettings: [.swiftLanguageMode(.v6)]),
    ]
)
