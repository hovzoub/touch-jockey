#!/bin/bash
# Record generated decks in a muted engine and verify the exported files.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${1:-}" = "--no-build" ] || ./build.sh >/dev/null
swiftc -O -target arm64-apple-macos13.0 -I build/obj -L build/obj -lTJCore \
  -o build/obj/recording_test scripts/recording_test.swift
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
CFFIXED_USER_HOME="$tmp" build/obj/recording_test "$tmp"
