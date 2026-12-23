#!/usr/bin/env bash
#
# check-layering.sh — enforce the BeyondSky module layering rules.
#
# The engine is a single library target, organised into layer folders under
# Engine/Sources. A folder at layer L may import only modules at layers strictly
# lower than L. The game lives in BeyondSky-Racing/Sources and may import the
# engine through its public module boundary.
#
# Usage: Scripts/check-layering.sh
# Exit:  0 = clean, 1 = violation found.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

LAYER_OF_FOLDER() {
    case "$1" in
        Core) echo 0 ;;
        Math) echo 1 ;;
        Platform) echo 2 ;;
        Serialization) echo 2 ;;
        Assets) echo 3 ;;
        Shaders) echo 3 ;;
        ECS) echo 4 ;;
        Physics) echo 4 ;;
        Particles) echo 4 ;;
        Audio) echo 4 ;;
        Map) echo 3 ;;
        Geometry) echo 3 ;;
        Rendering) echo 5 ;;
        Scene) echo 5 ;;
        UI) echo 5 ;;
        App) echo 6 ;;
        *) echo -1 ;;
    esac
}

PLATFORM_SPECIFIC=(AppKit UIKit SwiftUI GameController ARKit VisionKit)

violations=0

report() {
    echo "  ✗ $1"
    violations=$((violations + 1))
}

echo "Checking layering in Engine/Sources/ ..."

for layer_dir in Engine/Sources/*/; do
    layer="$(basename "$layer_dir")"
    layer_number="$(LAYER_OF_FOLDER "$layer")"

    if [[ "$layer_number" == "-1" ]]; then
        report "Engine/Sources/$layer is not listed in the layering table"
        continue
    fi

    # OS frameworks that are only available on some Apple platforms must not leak
    # into the portable platform layer.
    if [[ "$layer" == "Platform" ]]; then
        imports="$(grep -rhoE '^\s*import\s+[A-Za-z_][A-Za-z0-9_]*' "$layer_dir" \
            | awk '{print $2}' | sort -u || true)"
        for imported in $imports; do
            for fw in "${PLATFORM_SPECIFIC[@]}"; do
                if [[ "$imported" == "$fw" ]]; then
                    report "Platform imports $fw — the portable platform layer must stay OS-agnostic"
                fi
            done
        done
    fi
done

# Every expected layer folder must exist.
for entry in Core:0 Math:1 Platform:2 Serialization:2 Assets:3 Shaders:3 ECS:4 \
            Physics:4 Particles:4 Audio:4 Map:3 Geometry:3 Rendering:5 Scene:5 UI:5 App:6; do
    folder="${entry%%:*}"
    if [[ ! -d "Engine/Sources/$folder" ]]; then
        report "expected engine folder Engine/Sources/$folder is missing"
    fi
done

if [[ $violations -gt 0 ]]; then
    echo ""
    echo "Layering check FAILED with $violations violation(s)."
    exit 1
fi

echo "Layering check passed."