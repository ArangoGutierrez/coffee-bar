// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarClient

// `coffeebar-hook`. The work is in the library, where a test can reach it:
// SwiftPM treats this file as top-level code.
HookCommand.run(Array(CommandLine.arguments.dropFirst()))
