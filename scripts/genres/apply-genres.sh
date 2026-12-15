#!/bin/bash
# Writes the genres guessed from the audio over missing, vague or far-off ones (see
# apply_genres.swift). Dry run unless --apply. Builds TJCore via build.sh unless --no-build.
#   scripts/genres/apply-genres.sh [--no-build] [--apply] [--min 0.45] [--csv changes.csv]
set -euo pipefail
cd "$(dirname "$0")/../.."
if [ "${1:-}" = "--no-build" ]; then shift; else ./build.sh >/dev/null; fi
if [[ " $* " == *" --apply "* ]] && pgrep -x TouchJockey >/dev/null; then
  echo "Quit Touch Jockey first: it keeps the genre overrides in memory and would write over these." >&2
  exit 1
fi
swiftc -O -target arm64-apple-macos13.0 -I build/obj -L build/obj -lTJCore \
  -o build/obj/apply_genres scripts/genres/apply_genres.swift
build/obj/apply_genres "$@"
