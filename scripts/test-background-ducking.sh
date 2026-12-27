#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/hongguo-background-ducking.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
xcrun swiftc -swift-version 5 -O -suppress-warnings \
  Sources/Media/BackgroundDucking.swift \
  Tests/BackgroundDuckingSelfTest.swift -o "$test_dir/background-ducking"
"$test_dir/background-ducking"
