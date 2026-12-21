#!/bin/bash
# Builds TJCore (via build.sh unless --no-build) and runs the track structure and transition planning test (no audio).
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${1:-}" = "--no-build" ] || ./build.sh >/dev/null
swiftc -O -target arm64-apple-macos13.0 -I build/obj -L build/obj -lTJCore \
  -o build/obj/structure_test scripts/structure_test.swift
build/obj/structure_test
