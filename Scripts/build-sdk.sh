#!/usr/bin/env bash
#
# build-sdk.sh — builds the BeyondSky SDK folder that the Editor's Project Browser
# uses to create and update standalone game projects.
#
# Output layout:
#   SDK/
#     version.json                  engine version and build timestamp
#     Engine/BeyondSky.xcframework  universal (arm64 + x86_64) static XCFramework
#     Optional/Engine/Sources       engine source code (for reading/reference)
#     Optional/Editor/Sources       editor source code (for reading/reference)
#     Template/                     standalone Xcode game project template
#
# Usage:  ./Scripts/build-sdk.sh [Debug|Release]
set -euo pipefail

CONFIGURATION="${1:-Release}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK_DIR="$ROOT/SDK"
BUILD_DIR="$ROOT/.build-engine"
ENGINE_VERSION="0.2.0"

echo "=== Building BeyondSky SDK ($ENGINE_VERSION, $CONFIGURATION) ==="

if ! xcodebuild -version >/dev/null 2>&1; then
    echo "ERROR: xcodebuild is required to build BeyondSky.xcframework" >&2
    exit 1
fi

# 1. Regenerate Xcode project files (including Template/__PROJECT_NAME__.xcodeproj)
python3 "$ROOT/Scripts/gen-projects.py"

# 2. Archive macOS universal (arm64 + x86_64) framework and wrap in BeyondSky.xcframework
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
ARCHIVE_PATH="$BUILD_DIR/BeyondSky-macOS.xcarchive"
XCF_OUT="$BUILD_DIR/BeyondSky.xcframework"

echo "Archiving BeyondSky.framework (arm64 + x86_64, library evolution)..."
xcodebuild archive \
    -project "$ROOT/Engine/BeyondSky.xcodeproj" \
    -scheme BeyondSky \
    -configuration "$CONFIGURATION" \
    -destination "generic/platform=macOS" \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    SKIP_INSTALL=NO \
    BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
    -archivePath "$ARCHIVE_PATH" \
    -quiet

BUILT_FW="$ARCHIVE_PATH/Products/Library/Frameworks/BeyondSky.framework"
if [[ ! -d "$BUILT_FW" ]]; then
    echo "ERROR: BeyondSky.framework not found in archive output at $BUILT_FW" >&2
    exit 1
fi

echo "Packaging BeyondSky.xcframework..."
xcodebuild -create-xcframework \
    -framework "$BUILT_FW" \
    -output "$XCF_OUT" >/dev/null

# 3. Assemble SDK directory
rm -rf "$SDK_DIR"
mkdir -p "$SDK_DIR/Engine" "$SDK_DIR/Optional/Engine" "$SDK_DIR/Optional/Editor" "$SDK_DIR/Template"

cp -R "$XCF_OUT" "$SDK_DIR/Engine/BeyondSky.xcframework"
cp -R "$ROOT/Engine/Sources" "$SDK_DIR/Optional/Engine/Sources"
cp -R "$ROOT/Editor/Sources" "$SDK_DIR/Optional/Editor/Sources"
cp -R "$ROOT/Template/." "$SDK_DIR/Template/"

BUILT_DATE="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
cat > "$SDK_DIR/version.json" <<EOF
{
  "built" : "$BUILT_DATE",
  "engineVersion" : "$ENGINE_VERSION"
}
EOF

ARCH_INFO="$(lipo -info "$SDK_DIR/Engine/BeyondSky.xcframework/macos-arm64_x86_64/BeyondSky.framework/BeyondSky" | cut -d: -f3)"
echo "SDK staged into $SDK_DIR"
echo "  Engine version: $ENGINE_VERSION ($BUILT_DATE)"
echo "  XCFramework: BeyondSky.xcframework ($ARCH_INFO)"
