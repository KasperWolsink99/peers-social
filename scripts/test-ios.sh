#!/usr/bin/env bash
# Build/install the Debug app and run the shared HTTP suite. Compatible with macOS Bash 3.2.
set -Eeuo pipefail

usage() {
    cat <<'HELP'
Usage: ./scripts/test-ios.sh [--device SIMULATOR_UDID] [--peer-device SIMULATOR_UDID] [--third-device SIMULATOR_UDID]
                         [--skip-onward-propagation] [pytest options]

Sets up Python, selects and boots three available iOS simulators, builds and installs
Peers on all three, and runs the whole test suite. Shuts down only simulators it booted.
Use --device, --peer-device, and --third-device to override automatic selection.
Use --skip-onward-propagation to explicitly skip three-device scenarios and use two simulators.

Examples:
  ./scripts/test-ios.sh
  ./scripts/test-ios.sh -k profiles
  ./scripts/test-ios.sh --device YOUR_SIMULATOR_UDID -x
  ./scripts/test-ios.sh --device FIRST_UDID --peer-device SECOND_UDID -k peer

Requires macOS, full Xcode with an installed iOS simulator runtime, and Python 3.11+.
Uses the selected simulator's Peers installation; do not interact with it during tests.
HELP
}

requested_device=""
requested_peer_device=""
requested_third_device=""
skip_onward_propagation=0
pytest_args=()
while (($#)); do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --device)
            if (($# < 2)); then printf 'ERROR: --device requires a simulator UDID.\n' >&2; exit 2; fi
            requested_device="$2"; shift 2 ;;
        --peer-device)
            if (($# < 2)); then printf 'ERROR: --peer-device requires a simulator UDID.\n' >&2; exit 2; fi
            requested_peer_device="$2"; shift 2 ;;
        --third-device)
            if (($# < 2)); then printf 'ERROR: --third-device requires a simulator UDID.\n' >&2; exit 2; fi
            requested_third_device="$2"; shift 2 ;;
        --skip-onward-propagation)
            skip_onward_propagation=1; pytest_args+=("$1"); shift ;;
        --) shift; pytest_args+=("$@"); break ;;
        *) pytest_args+=("$1"); shift ;;
    esac
done

if [[ "$skip_onward_propagation" == 1 && -n "$requested_third_device" ]]; then
    printf 'ERROR: --third-device conflicts with --skip-onward-propagation.\n' >&2
    exit 2
fi

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"
step="checking prerequisites"
logs=""
device=""
booted_here=0
peer_device=""
peer_booted_here=0
third_device=""
third_booted_here=0
active_pid=""
started_at=$SECONDS

progress() { printf '\n[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }

cleanup() {
    local result=$?
    trap - EXIT INT TERM
    set +e
    if [[ -n "$active_pid" ]]; then
        kill -TERM "$active_pid" 2>/dev/null
        wait "$active_pid" 2>/dev/null
    fi
    if [[ "$third_booted_here" == 1 ]]; then
        progress 'Shutting down the third simulator started by this script...'
        if ! xcrun simctl shutdown "$third_device" >> "$logs/cleanup.log" 2>&1; then
            printf 'WARNING: Third simulator shutdown failed; see %s/cleanup.log\n' "$logs" >&2
            [[ "$result" != 0 ]] || result=1
        fi
    fi
    if [[ "$peer_booted_here" == 1 ]]; then
        progress 'Shutting down the peer simulator started by this script...'
        if ! xcrun simctl shutdown "$peer_device" >> "$logs/cleanup.log" 2>&1; then
            printf 'WARNING: Peer simulator shutdown failed; see %s/cleanup.log\n' "$logs" >&2
            [[ "$result" != 0 ]] || result=1
        fi
    fi
    if [[ "$booted_here" == 1 ]]; then
        progress '[7/7] Shutting down the simulator started by this script...'
        if ! xcrun simctl shutdown "$device" >> "$logs/cleanup.log" 2>&1; then
            printf 'WARNING: Simulator shutdown failed; see %s/cleanup.log\n' "$logs" >&2
            [[ "$result" != 0 ]] || result=1
        fi
    elif [[ -n "$device" ]]; then
        progress '[7/7] Leaving the previously booted simulator running.'
    fi
    if [[ "$result" == 0 ]]; then
        progress "Done. Tests passed. Total time: $((SECONDS - started_at)) seconds."
    else
        progress "Stopped during: $step (exit $result)."
    fi
    [[ -z "$logs" ]] || printf 'Logs: %s\n' "$logs"
    exit "$result"
}
trap cleanup EXIT
trap 'step="interrupted"; exit 130' INT
trap 'step="terminated"; exit 143' TERM

# Keep noisy tooling in a log, but report ongoing progress every 15 seconds.
run_logged() {
    local label="$1" logfile="$2" result elapsed=0
    shift 2
    printf '  Log: %s\n' "$logfile"
    "$@" > "$logfile" 2>&1 &
    active_pid=$!
    while kill -0 "$active_pid" 2>/dev/null; do
        sleep 1
        elapsed=$((elapsed + 1))
        if ((elapsed % 15 == 0)); then
            printf '  %s still running (%ss)...\n' "$label" "$elapsed"
        fi
    done
    if wait "$active_pid"; then
        active_pid=""
        printf '  %s complete.\n' "$label"
    else
        result=$?
        active_pid=""
        printf '\nERROR: %s failed (exit %s). Last log lines:\n' "$label" "$result" >&2
        tail -n 60 "$logfile" >&2
        return "$result"
    fi
}

progress '[1/7] Checking prerequisites...'
[[ "$(uname -s)" == Darwin ]] || { printf 'ERROR: This launcher requires macOS.\n' >&2; exit 1; }
for tool in python3 xcrun xcodebuild; do
    command -v "$tool" >/dev/null || { printf 'ERROR: Missing required command: %s\n' "$tool" >&2; exit 1; }
done
python3 -c 'import sys; sys.exit("Python 3.11 or newer is required.") if sys.version_info < (3, 11) else None'
mkdir -p build/test-logs
logs="$(mktemp -d "$project_root/build/test-logs/run.XXXXXX")"
run_logged 'Xcode check' "$logs/xcode.log" xcodebuild -version

step="Python setup"
progress '[2/7] Preparing Python environment and dependencies...'
venv="${PEERS_TEST_VENV:-$project_root/tests/.venv}"
if [[ ! -x "$venv/bin/python" ]]; then
    run_logged 'Virtual environment setup' "$logs/venv.log" python3 -m venv "$venv"
fi
python="$venv/bin/python"
run_logged 'Dependency installation' "$logs/dependencies.log" \
    "$python" -m pip install --disable-pip-version-check -r tests/requirements.txt

step="simulator setup"
# The interoperability runner keeps setup/cleanup here and supplies a callback.
simulator_count="${PEERS_TEST_DEVICE_COUNT:-3}"
if [[ "$skip_onward_propagation" == 1 && "$simulator_count" == 3 ]]; then simulator_count=2; fi
progress "[3/7] Selecting and booting $simulator_count simulators..."
run_logged 'Simulator discovery' "$logs/devices.json" xcrun simctl list devices available --json
selection="$("$python" - "$logs/devices.json" "$requested_device" "$requested_peer_device" "$requested_third_device" "$simulator_count" <<'PY'
import json
import sys
with open(sys.argv[1]) as stream:
    catalog = json.load(stream)
devices = [device for runtime, group in catalog['devices'].items()
           if '.iOS-' in runtime for device in group if device.get('isAvailable', True)]
count = int(sys.argv[5])
requested = sys.argv[2:2 + count]
reserved = {udid for udid in requested if udid}
if len(reserved) != len([udid for udid in requested if udid]):
    sys.exit('--device, --peer-device, and --third-device must select different simulators.')
devices.sort(key=lambda device: (
    device['state'] != 'Booted',
    device['name'] != 'iPhone 16 Pro',
    not device['name'].startswith('iPhone'), device['name']))

selected = set()
for requested_id, option in zip(requested, ('--device', '--peer-device', '--third-device')):
    candidates = [d for d in devices if d['udid'] not in selected
                  and (d['udid'] == requested_id if requested_id else d['udid'] not in reserved)]
    if not candidates:
        if requested_id:
            sys.exit(f'No matching available iOS simulator. Check {option}.')
        sys.exit(f'This run requires {count} available iOS simulators. '
                 'Create additional iOS simulators in Xcode and rerun ./scripts/test-ios.sh. '
                 'To explicitly skip three-device scenarios, use --skip-onward-propagation.')
    device = candidates[0]
    selected.add(device['udid'])
    print(device['udid'])
    print(device['state'])
    print(device['name'])
PY
)"
device="$(printf '%s\n' "$selection" | sed -n '1p')"
device_state="$(printf '%s\n' "$selection" | sed -n '2p')"
device_name="$(printf '%s\n' "$selection" | sed -n '3p')"
printf '  Using %s (%s).\n' "$device_name" "$device"
if [[ "$device_state" != Booted ]]; then
    run_logged 'Simulator boot' "$logs/boot.log" xcrun simctl boot "$device"
    booted_here=1
fi
run_logged 'Simulator readiness' "$logs/bootstatus.log" xcrun simctl bootstatus "$device" -b
if ((simulator_count >= 2)); then
    peer_device="$(printf '%s\n' "$selection" | sed -n '4p')"
    peer_state="$(printf '%s\n' "$selection" | sed -n '5p')"
    peer_name="$(printf '%s\n' "$selection" | sed -n '6p')"
    printf '  Using peer %s (%s).\n' "$peer_name" "$peer_device"
    if [[ "$peer_state" != Booted ]]; then
        run_logged 'Peer simulator boot' "$logs/peer-boot.log" xcrun simctl boot "$peer_device"
        peer_booted_here=1
    fi
    run_logged 'Peer simulator readiness' "$logs/peer-bootstatus.log" xcrun simctl bootstatus "$peer_device" -b

fi

if ((simulator_count >= 3)); then
    third_device="$(printf '%s\n' "$selection" | sed -n '7p')"
    third_state="$(printf '%s\n' "$selection" | sed -n '8p')"
    third_name="$(printf '%s\n' "$selection" | sed -n '9p')"
    printf '  Using third peer %s (%s).\n' "$third_name" "$third_device"
    if [[ "$third_state" != Booted ]]; then
        run_logged 'Third simulator boot' "$logs/third-boot.log" xcrun simctl boot "$third_device"
        third_booted_here=1
    fi
    run_logged 'Third simulator readiness' "$logs/third-bootstatus.log" xcrun simctl bootstatus "$third_device" -b
fi

step="Debug app build"
progress '[4/7] Building the Debug app (the first build can take several minutes)...'
derived_data="$project_root/build/http-tests"
run_logged 'Debug build' "$logs/build.log" xcodebuild \
    -project ios/Peers.xcodeproj -scheme Peers -configuration Debug \
    -destination "platform=iOS Simulator,id=$device" \
    -derivedDataPath "$derived_data" CODE_SIGNING_ALLOWED=NO build

step="app installation"
progress '[5/7] Installing the Debug app...'
run_logged 'App installation' "$logs/install.log" xcrun simctl install "$device" \
    "$derived_data/Build/Products/Debug-iphonesimulator/Peers.app"
if [[ -n "$peer_device" ]]; then
    run_logged 'Peer app installation' "$logs/peer-install.log" xcrun simctl install "$peer_device" \
        "$derived_data/Build/Products/Debug-iphonesimulator/Peers.app"
    pytest_args+=(--ios-peer-device "$peer_device")
fi

if [[ -n "$third_device" ]]; then
    run_logged 'Third app installation' "$logs/third-install.log" xcrun simctl install "$third_device" \
        "$derived_data/Build/Products/Debug-iphonesimulator/Peers.app"
    pytest_args+=(--ios-third-device "$third_device")
fi

if [[ -n "${PEERS_TEST_AFTER_SETUP:-}" ]]; then
    step="interoperability tests"
    "$PEERS_TEST_AFTER_SETUP" "$device" ${pytest_args[@]+"${pytest_args[@]}"} &
    active_pid=$!
    wait "$active_pid"
    active_pid=""
    exit 0
fi

step="HTTP tests"
progress '[6/7] Running HTTP tests. Each test launches a fresh app instance...'
"$python" -u -m pytest -c tests/pyproject.toml tests -v --tb=short \
    ${pytest_args[@]+"${pytest_args[@]}"} --ios-device "$device" 2>&1 | tee "$logs/pytest.log"
