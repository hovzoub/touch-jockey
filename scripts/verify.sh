#!/bin/bash
# Local macOS verification. Builds once, never starts the GUI or changes output devices.
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
    "") suites=(coach crates genres playback mixer auto) ;;
    --quick) suites=(coach crates genres) ;;
    *) echo "Usage: bash scripts/verify.sh [--quick]" >&2; exit 2 ;;
esac

for tool in git swiftc codesign node python3; do
    command -v "$tool" >/dev/null || { echo "Missing tool: $tool" >&2; exit 1; }
done
echo "Checking $(git rev-parse --short HEAD) and local changes"
git diff --check HEAD
swiftc --version
./build.sh
codesign --verify --strict build/TouchJockey.app
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [[ "${1:-}" == --quick ]]; then
    node scripts/lane_test.cjs
else
    export TJ_TEST_AUDIO="$work/audio"
    mkdir "$TJ_TEST_AUDIO"
    python3 scripts/playback_fixtures.py "$TJ_TEST_AUDIO"
fi

for suite in "${suites[@]}"; do
    echo "Running $suite"
    bash "scripts/${suite}_test.sh" --no-build 2>&1 | tee "$work/$suite.log"
done

echo "Passed build, signature, lane gestures and ${suites[*]} tests that ran."
if [[ "${1:-}" == --quick ]]; then
    echo "Quick run excludes playback, mixer and Auto."
fi
grep -Hi 'skip:' "$work"/*.log || true
