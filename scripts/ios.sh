#!/bin/bash
# Set up, build, or test the iOS app from this checkout or worktree, one build at a time.
set -euo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ios.sh"
ROOT="$(cd "$(dirname "$SELF")/.." && pwd)"
IOS="$ROOT/ios"
LOG="$IOS/build/ios.log"
SIMULATOR="${DSH_SIMULATOR:-DSH Remote Duo}"
source "$ROOT/scripts/build-lock.sh"

usage() {
    echo "Usage: scripts/ios.sh setup | build | test [-only-testing:DSHRemoteTests/<Suite>]" >&2
    exit 2
}

# A new worktree has neither the ignored signing settings nor the generated project.
setup() {
    local main
    main="$(dirname "$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)")"
    if [[ ! -e "$IOS/Config/Local.xcconfig" && -f "$main/ios/Config/Local.xcconfig" ]]; then
        ln -s "$main/ios/Config/Local.xcconfig" "$IOS/Config/Local.xcconfig"
        echo "Linked Local.xcconfig from the main checkout."
    fi
    (cd "$IOS" && xcodegen generate --quiet)
    echo "Project: $IOS/DSHRemote.xcodeproj"
}

run() {
    local status=0
    mkdir -p "$(dirname "$LOG")"
    (cd "$IOS" && xcodebuild -project DSHRemote.xcodeproj -scheme DSHRemote \
        -destination "platform=iOS Simulator,name=$SIMULATOR" -derivedDataPath DerivedData "$@") > "$LOG" 2>&1 || status=$?
    grep -E 'error:|recorded an issue|Test run with|\*\* (BUILD|TEST)' "$LOG" | sort -u | head -40 || true
    echo "Full log: $LOG"
    return "$status"
}

case "${1:-}" in
setup) [[ $# == 1 ]] || usage; setup ;;
build)
    [[ $# == 1 ]] || usage
    hold_build_lock "$SELF" "$@"
    setup
    run build
    ;;
test)
    hold_build_lock "$SELF" "$@"
    setup
    shift
    run "$@" test
    # A misspelled filter runs nothing and still counts as success in xcodebuild.
    if ! grep -qE 'Test run with [1-9][0-9]* test' "$LOG"; then
        echo "No tests ran. Check the -only-testing name." >&2
        exit 1
    fi
    ;;
*) usage ;;
esac
