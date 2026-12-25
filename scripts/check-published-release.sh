#!/bin/bash
# Copyright 2026 Carlos Eduardo Arango Gutierrez
# SPDX-License-Identifier: Apache-2.0
#
# Refuses a site that announces a version nobody can download.
#
# Every installed copy reads site/latest.json from the published site and offers the
# version it names. So the disk image of that version has to be public first, and it has to
# be the one whose SHA-256 the changelog states. `.github/workflows/pages.yml` runs this
# before a deploy. A draft release answers 404 here, as it does for every visitor.
#
# Usage: scripts/check-published-release.sh [ROOT [BASE_URL]]
#
# The arguments exist for the tests. The defaults are this checkout and the public releases.

set -euo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
BASE_URL="${2:-https://github.com/ArangoGutierrez/coffee-bar/releases/download}"

die() { echo "error: $*" >&2; exit 1; }

VERSION="$(sed -nE 's/.*"version"[[:space:]]*:[[:space:]]*"([0-9]+\.[0-9]+\.[0-9]+)".*/\1/p' \
    "${ROOT}/site/latest.json" | head -1)"
[ -n "${VERSION}" ] || die "site/latest.json states no version"

# Only inside the entry of this version: the next entry states the digest of another image.
STATED="$(awk -v heading="## [${VERSION}]" '
    index($0, "## [") == 1 { inside = (index($0, heading) == 1) }
    inside && /^\| SHA-256 \|/ { print; exit }
' "${ROOT}/CHANGELOG.md" | sed -nE 's/.*`([0-9a-f]{64})`.*/\1/p')"
[ -n "${STATED}" ] || die "CHANGELOG.md states no SHA-256 for ${VERSION}"

IMAGE="coffee-bar-${VERSION}.dmg"
URL="${BASE_URL}/v${VERSION}/${IMAGE}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/coffee-bar-published.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT

# To a file and with its own exit code. Piped into shasum, a failed download would be
# hashed as an empty image.
if ! curl --fail --location --silent --retry 3 --max-time 300 --output "${WORK}/image" "${URL}" \
    || [ ! -s "${WORK}/image" ]; then
    die "${IMAGE} is not published at ${URL}"
fi

FOUND="$(shasum -a 256 "${WORK}/image" | cut -d ' ' -f 1)"
[ "${FOUND}" = "${STATED}" ] \
    || die "the published ${IMAGE} has SHA-256 ${FOUND}, CHANGELOG.md states ${STATED}"

echo "published: ${IMAGE} matches CHANGELOG.md"
