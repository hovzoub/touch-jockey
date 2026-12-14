#!/bin/bash
# Muted regressions using local synthetic tracks. Requires Python 3 and Node.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${1:-}" = "--no-build" ] || ./build.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
node scripts/lane_test.cjs
if [[ -z "${TJ_TEST_AUDIO:-}" ]]; then
    TJ_TEST_AUDIO="$work"
    python3 scripts/playback_fixtures.py "$TJ_TEST_AUDIO"
fi
swiftc -O -target arm64-apple-macos13.0 -I build/obj -L build/obj -lTJCore \
    -o "$work/playback" scripts/playback_test.swift
"$work/playback" "$TJ_TEST_AUDIO"
