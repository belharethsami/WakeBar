#!/bin/zsh

set -euo pipefail

project_dir="${0:A:h:h}"
app_bundle="$project_dir/dist/WakeBar.app"
executable="$app_bundle/Contents/MacOS/WakeBar"
support_dir="$HOME/Library/Application Support/WakeBar"
marker="$support_dir/closed-lid-owned"
heartbeat="$support_dir/closed-lid-heartbeat"
installed_guard="$support_dir/WakeBarGuard"
sudoers_file="/private/etc/sudoers.d/wakebar_closed_lid"
log_file=$(mktemp -t wakebar-closed-lid)
app_pid=""
caffeinate_pid=""
fixture_owns_override=0

sleep_is_disabled() {
    /usr/sbin/ioreg -r -c IOPMrootDomain -d 1 | \
        /usr/bin/grep -q '"SleepDisabled" = Yes'
}

force_normal_sleep() {
    /usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0 >/dev/null 2>&1 || true
}

cleanup() {
    if [[ -n "$app_pid" ]] && kill -0 "$app_pid" 2>/dev/null; then
        kill "$app_pid" 2>/dev/null || true
    fi
    if [[ -n "$caffeinate_pid" ]] && kill -0 "$caffeinate_pid" 2>/dev/null; then
        kill "$caffeinate_pid" 2>/dev/null || true
    fi
    if [[ "$fixture_owns_override" == 1 ]]; then
        force_normal_sleep
    elif [[ -n "$app_pid" && -f "$marker" ]] && /usr/bin/grep -Fxq "pid=$app_pid" "$marker"; then
        # The watchdog remains responsible if cleanup fails.
        if /usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0; then
            rm -f "$heartbeat" "$marker"
        fi
    fi
    rm -f "$log_file"
}
trap cleanup EXIT

if [[ ! -e "$sudoers_file" ]]; then
    print -u2 "Closed-Lid Support is not installed. Install it from WakeBar first."
    exit 2
fi

if [[ -e "$marker" ]]; then
    print -u2 "Finish the existing WakeBar session before running this test."
    exit 2
fi

mode="${1:-}"
case "$mode" in
    --observe-external)
        sleep_is_disabled || { print -u2 "This test needs an active external override."; exit 2; }
        ;;
    "")
        if sleep_is_disabled; then
            print -u2 "External sleep override active. Use --observe-external to test coexistence."
            exit 2
        fi
        ;;
    *) print -u2 "Unknown test option: $mode"; exit 2 ;;
esac

"$project_dir/scripts/build-app.sh" >/dev/null

start_external_session() {
    "$executable" --start-for "$1" --closed-lid --quit-after-session >"$log_file" 2>&1 &
    app_pid=$!
    for _ in {1..80}; do
        caffeinate_pid=$(pgrep -P "$app_pid" -x caffeinate 2>/dev/null || true)
        [[ -n "$caffeinate_pid" ]] && break
        sleep 0.1
    done
    [[ -n "$caffeinate_pid" && ! -e "$marker" && ! -e "$heartbeat" ]]
    sleep_is_disabled
}

wait_for_exit() {
    for _ in {1..150}; do
        if ! kill -0 "$app_pid" 2>/dev/null; then break; fi
        sleep 0.1
    done
    if kill -0 "$app_pid" 2>/dev/null; then
        print -u2 "WakeBar did not exit after the timed session."
        exit 1
    fi
    wait "$app_pid"
    app_pid=""
    caffeinate_pid=""
}

if [[ "$mode" != --observe-external ]]; then
    # Recheck after the build before creating the test-owned fixture.
    if sleep_is_disabled || [[ -e "$marker" ]]; then exit 2; fi
    /usr/bin/sudo -n /usr/bin/pmset -a disablesleep 1
    fixture_owns_override=1
fi

start_external_session 4
wait_for_exit
sleep_is_disabled
[[ ! -e "$marker" && ! -e "$heartbeat" ]]
print "Passed: a timed session started and ended with the external override intact."
if [[ "$mode" == --observe-external ]]; then exit 0; fi

start_external_session 8
/usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0
fixture_owns_override=0
for _ in {1..60}; do
    if [[ -f "$marker" ]] && /usr/bin/grep -Fxq "pid=$app_pid" "$marker" && sleep_is_disabled; then break; fi
    sleep 0.1
done
/usr/bin/grep -Fxq "pid=$app_pid" "$marker"
[[ -f "$heartbeat" ]]
sleep_is_disabled
wait_for_exit
if sleep_is_disabled || [[ -e "$marker" || -e "$heartbeat" ]]; then exit 1; fi
print "Passed: WakeBar acquired the released override and cleaned it up at expiry."

"$executable" --start-for 6 --closed-lid --quit-after-session >"$log_file" 2>&1 &
app_pid=$!

for _ in {1..80}; do
    caffeinate_pid=$(pgrep -P "$app_pid" -x caffeinate 2>/dev/null || true)
    if sleep_is_disabled && [[ -n "$caffeinate_pid" ]]; then
        break
    fi
    sleep 0.1
done

if ! sleep_is_disabled; then
    print -u2 "WakeBar did not enable the kernel SleepDisabled state."
    sed -n '1,160p' "$log_file" >&2
    exit 1
fi
[[ -n "$caffeinate_pid" ]]
command_line=$(ps -p "$caffeinate_pid" -o command=)
[[ "$command_line" == *"-i"* ]]
if [[ "$command_line" == *"-d"* ]]; then
    print -u2 "Closed-lid session unexpectedly requested a display-sleep assertion."
    exit 1
fi
assertions=$(pmset -g assertions)
if print "$assertions" | rg -q "pid $caffeinate_pid\(caffeinate\).*PreventUserIdleDisplaySleep"; then
    print -u2 "Closed-lid session unexpectedly prevented display sleep."
    print -u2 "$assertions"
    exit 1
fi
[[ -f "$marker" ]]
[[ -f "$heartbeat" ]]
[[ -x "$installed_guard" ]]
/bin/launchctl print "gui/$(id -u)/app.wakebar.closed-lid-guard" >/dev/null

for _ in {1..100}; do
    if ! kill -0 "$app_pid" 2>/dev/null; then
        break
    fi
    sleep 0.1
done

if kill -0 "$app_pid" 2>/dev/null; then
    print -u2 "WakeBar did not exit after the closed-lid timed session."
    exit 1
fi
wait "$app_pid"
app_pid=""
caffeinate_pid=""

if sleep_is_disabled; then
    print -u2 "WakeBar left SleepDisabled enabled after normal session cleanup."
    exit 1
fi
[[ ! -e "$marker" ]]
[[ ! -e "$heartbeat" ]]

"$executable" --start-for 300 --closed-lid >"$log_file" 2>&1 &
app_pid=$!

for _ in {1..80}; do
    caffeinate_pid=$(pgrep -P "$app_pid" -x caffeinate 2>/dev/null || true)
    if sleep_is_disabled && [[ -n "$caffeinate_pid" ]]; then
        break
    fi
    sleep 0.1
done

if ! sleep_is_disabled; then
    print -u2 "WakeBar did not enable SleepDisabled for the crash-recovery test."
    exit 1
fi

kill -9 "$app_pid"
wait "$app_pid" 2>/dev/null || true
app_pid=""
caffeinate_pid=""

touch -t 200001010000 "$heartbeat"
"$installed_guard"

if sleep_is_disabled; then
    print -u2 "WakeBarGuard did not restore normal sleep after a simulated crash."
    exit 1
fi
[[ ! -e "$marker" ]]
[[ ! -e "$heartbeat" ]]

print "Closed-lid integration test passed: display sleep allowed, enable verification, timed cleanup, and watchdog crash recovery."
