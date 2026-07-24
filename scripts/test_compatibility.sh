#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d)"

trap 'rm -rf "$TEST_DIR"' EXIT

swiftc -parse-as-library \
  "$ROOT_DIR/Sources/MacTool/BatteryReader.swift" \
  "$ROOT_DIR/scripts/compatibility_test.swift" \
  -o "$TEST_DIR/MacToolCompatibilityTests"

"$TEST_DIR/MacToolCompatibilityTests"
