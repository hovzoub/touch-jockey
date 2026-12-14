#!/bin/bash
# Builds TJCore (via build.sh unless --no-build) and runs the remote library test.
# Offline parts always run; the live part lists and fetches one file from $TJ_REMOTE_HOST
# (default serenity-remote) and is skipped if it can't be reached. Never writes the real caches.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${1:-}" = "--no-build" ] || ./build.sh >/dev/null
swiftc -O -target arm64-apple-macos13.0 -I build/obj -L build/obj -lTJCore \
  -o build/obj/remote_test scripts/remote_test.swift
build/obj/remote_test
