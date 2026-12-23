#!/usr/bin/env bash
#
# build-engine.sh — builds the engine SDK and stages BeyondSky.xcframework into the
# Racing project, so both the Editor's Project Browser and BeyondSky-Racing work
# standalone.
#
# Usage:  ./Scripts/build-engine.sh [Debug|Release]
# Output: SDK/Engine/BeyondSky.xcframework and BeyondSky-Racing/Engine/BeyondSky.xcframework
set -euo pipefail

CONFIGURATION="${1:-Release}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT="$ROOT/BeyondSky-Racing/Engine"

"$ROOT/Scripts/build-sdk.sh" "$CONFIGURATION"

XCF="$ROOT/SDK/Engine/BeyondSky.xcframework"
if [[ ! -d "$XCF" ]]; then
  echo "ERROR: BeyondSky.xcframework not found in SDK output" >&2
  exit 1
fi

rm -rf "$OUTPUT/BeyondSky.framework" "$OUTPUT/BeyondSky.xcframework" "$OUTPUT/Source" "$OUTPUT/Shaders"
mkdir -p "$OUTPUT"
cp -R "$XCF" "$OUTPUT/BeyondSky.xcframework"
mkdir -p "$OUTPUT/Source" "$OUTPUT/Shaders"
cp -R "$ROOT/Engine/Sources/." "$OUTPUT/Source/"
cp "$ROOT/Engine/Sources/Shaders"/*.metal "$OUTPUT/Shaders/" 2>/dev/null || true

echo "Engine staged into $OUTPUT"
echo "  BeyondSky.xcframework ($(lipo -info "$OUTPUT/BeyondSky.xcframework/macos-arm64_x86_64/BeyondSky.framework/BeyondSky" | cut -d: -f3))"
