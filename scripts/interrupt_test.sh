#!/bin/bash
# Builds TJCore (via build.sh unless --no-build) and runs the muted engine test of interrupting a transition.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${1:-}" = "--no-build" ] || ./build.sh >/dev/null
swiftc -O -target arm64-apple-macos13.0 -I build/obj -L build/obj -lTJCore \
  -o build/obj/interrupt_test scripts/interrupt_test.swift
build/obj/interrupt_test
