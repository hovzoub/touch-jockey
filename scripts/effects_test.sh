#!/bin/bash
# Builds TJCore (via build.sh unless --no-build) and runs the muted engine test of the deck effects.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${1:-}" = "--no-build" ] || ./build.sh >/dev/null
swiftc -O -target arm64-apple-macos13.0 -I build/obj -L build/obj -lTJCore \
  -o build/obj/effects_test scripts/effects_test.swift
build/obj/effects_test
