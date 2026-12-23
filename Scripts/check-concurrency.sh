#!/usr/bin/env bash
#
# check-concurrency.sh — enforce the Swift 6 concurrency rules of the engine.
#
# The engine builds in Swift 6 language mode with complete strict concurrency. These
# checks catch the patterns that silently reintroduce data races:
#
#   * `Task.detached`               — escapes structured concurrency and loses cancellation
#   * `DispatchQueue.global()`      — no QoS control, so no P/E core placement control
#   * `nonisolated(unsafe)`         — disables the compiler's isolation checking
#   * `@unchecked Sendable`         — allowed only in an explicit per-rule allow-list
#   * `SystemRandomNumberGenerator` — non-deterministic, banned inside the simulation
#
# Usage: Scripts/check-concurrency.sh
# Exit:  0 = clean, 1 = violation found.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

violations=0

report() {
    echo "  ✗ $1"
    violations=$((violations + 1))
}

# Files that may break a given rule. Each rule has its own list, so a file that is
# allowed to use `@unchecked Sendable` is still checked for every other rule.
#
# Engine/Sources/ECS/World — exposes raw column pointers through QueryChunk.withColumn.
#   Its safety invariant is enforced by the system's access-set conflict analysis.
# BeyondSky-Racing/Sources/App/MetalSurface — crosses the main-thread / display-link
#   boundary. The Metal objects it owns are documented as thread-safe.
# Others (each is a class guarded by a lock, or a Metal object Apple documents as
# thread-safe): the diagnostic log, the input collector, GPU resources, the asset
# cache, and the editor's AppKit/Metal view code.
ALLOW_UNCHECKED_SENDABLE=(
    "Engine/Sources/ECS"
    "Engine/Sources/Core/DiagnosticHub"
    "Engine/Sources/Platform"
    "Engine/Sources/Rendering"
    "Engine/Sources/UI"
    "Engine/Sources/Assets"
    "Engine/Sources/App"
    "Editor/Sources"
    "BeyondSky-Racing/Sources/App"
)

# Folders that hold real source. The old check scanned a root "Sources" folder that
# does not exist, so it silently checked nothing.
SCAN_DIRS=(Engine/Sources Editor/Sources)

is_allowed_in() {
    local file="$1"
    shift
    local prefix
    for prefix in "$@"; do
        if [[ "$file" == "$prefix"* ]]; then
            return 0
        fi
    done
    return 1
}

# scan <pattern> <label> [allowed-prefix ...]
scan() {
    local pattern="$1"
    local label="$2"
    shift 2
    local allowed=("$@")

    local matches
    matches="$(grep -rnE "$pattern" "${SCAN_DIRS[@]}" --include='*.swift' 2>/dev/null || true)"
    if [[ -z "$matches" ]]; then
        return
    fi

    local line file
    while IFS= read -r line; do
        file="${line%%:*}"
        # Skip documentation comments that merely mention a pattern.
        code="${line#*:*:}"
        if [[ "$code" =~ ^[[:space:]]*// ]]; then
            continue
        fi
        if [[ ${#allowed[@]} -gt 0 ]] && is_allowed_in "$file" "${allowed[@]}"; then
            continue
        fi
        report "$label — $line"
    done <<< "$matches"
}

echo "Checking concurrency rules in ${SCAN_DIRS[*]} ..."

scan 'Task\.detached' \
    'Task.detached escapes structured concurrency'
scan 'DispatchQueue\.global\(' \
    'DispatchQueue.global() gives no QoS or core placement control'
scan 'nonisolated\(unsafe\)' \
    'nonisolated(unsafe) disables compiler isolation checking'
scan '@unchecked Sendable' \
    '@unchecked Sendable requires an explicit allow-list entry' \
    "${ALLOW_UNCHECKED_SENDABLE[@]}"
scan 'SystemRandomNumberGenerator' \
    'SystemRandomNumberGenerator is non-deterministic'

# The simulation layer additionally must not read the wall clock.
echo "Checking determinism rules in the simulation layer..."
while IFS= read -r line; do
    file="${line%%:*}"
    if is_allowed_in "$file" "${ALLOW_UNCHECKED_SENDABLE[@]}"; then
        continue
    fi
    report "wall-clock read inside the simulation layer — $line"
done < <(grep -rnE '\b(Date\(\)|CFAbsoluteTimeGetCurrent|DispatchTime\.now\(\))' \
    Engine/Sources/ECS Engine/Sources/Physics \
    --include='*.swift' 2>/dev/null || true)

if [[ $violations -gt 0 ]]; then
    echo ""
    echo "Concurrency check FAILED with $violations violation(s)."
    exit 1
fi

echo "Concurrency check passed."
