# Sourced by ios.sh and release.sh. One Xcode build at a time across every worktree of this repository.
# The kernel drops the lock when its holder exits, so a crash cannot leave a stale one.

# Re-runs the calling script under the lock. Returns only inside that second run.
hold_build_lock() {
    local lock owner status=0
    lock="$(git -C "$(dirname "$1")" rev-parse --path-format=absolute --git-common-dir)/dsh-ios-build.lock"
    owner="$lock.owner"
    if [[ "${DSH_BUILD_LOCK_HELD:-}" != "$lock" ]]; then
        DSH_BUILD_LOCK_HELD="$lock" /usr/bin/lockf -k -s -t 0 "$lock" /bin/bash "$@" || status=$?
        if [[ $status == 75 ]]; then
            echo "Refused: another build holds the lock. Wait for it; do not stop it." >&2
            cat "$owner" >&2 2>/dev/null || true
        fi
        exit "$status"
    fi
    refuse_running_xcodebuild
    printf 'pid %s since %s: %s\n' "$$" "$(date '+%H:%M:%S')" "$*" > "$owner"
}

# Catches builds that were started without these scripts. Builds inside Xcode itself stay invisible.
refuse_running_xcodebuild() {
    local running
    running="$(pgrep -x xcodebuild | paste -sd, - || true)"
    [[ -z "$running" ]] && return 0
    echo "Refused: xcodebuild is already running. Wait for it; do not stop it." >&2
    ps -o pid=,etime=,command= -p "$running" | cut -c1-200 >&2 || true
    exit 1
}
