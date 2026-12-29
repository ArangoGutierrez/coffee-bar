#!/bin/bash
# Copyright 2026 Carlos Eduardo Arango Gutierrez
# SPDX-License-Identifier: Apache-2.0
#
# Compiles the accent colour of the app into Assets.car. Run it after a change of
# Assets.xcassets, and commit both.
#
# The compiled file is committed because `actool` comes with Xcode and not with the
# Command Line Tools, and the Homebrew formula builds on Macs that have only those.
# `AccentColor_test.swift` holds the compiled file against the palette of the app.
set -euo pipefail
cd "$(dirname "$0")"
OUT="$(mktemp -d)"
trap 'rm -rf "${OUT}"' EXIT
xcrun actool --compile "${OUT}" --platform macosx --minimum-deployment-target 14.0 \
    --accent-color AccentColor --output-partial-info-plist "${OUT}/partial.plist" \
    --errors --warnings Assets.xcassets >"${OUT}/log" || { cat "${OUT}/log" >&2; exit 1; }
[ -s "${OUT}/Assets.car" ] || { cat "${OUT}/log" >&2; exit 1; }
command cp -f "${OUT}/Assets.car" Assets.car
echo "wrote Assets.car"
