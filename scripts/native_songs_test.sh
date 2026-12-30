#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[ -f build/obj/libTJCore.a ] || ./build.sh
swiftc -target arm64-apple-macos13.0 -parse-as-library -I build/obj -L build/obj -lTJCore \
  Sources/TouchJockey/{HotRipClient,NativeSongs,GetSongsModel}.swift scripts/native_songs_test.swift -o build/obj/native_songs_test
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
CFFIXED_USER_HOME="$tmp" TMPDIR="$tmp/" build/obj/native_songs_test "$tmp" "$@"
