#!/usr/bin/env bash
# Build/install the Debug app and run the shared HTTP suite. Compatible with macOS Bash 3.2.
set -Eeuo pipefail

usage() {
    cat <<'HELP'
Usage: ./scripts/test-ios.sh [--single-device | --two-device | --three-device] [--device SIMULATOR_UDID] [--peer-device SIMULATOR_UDID] [--third-device SIMULATOR_UDID]
                         [--skip-onward-propagation] [pytest options]

Sets up Python, builds the Debug app, starts up to three dedicated iOS simulators,
installs Peers on all selected simulators, and runs the whole test suite. Stops the dedicated slots afterward.
Use --device, --peer-device, and --third-device to specify already-booted simulators.
Use --skip-onward-propagation to explicitly skip three-device scenarios and use two simulators.

Examples:
  ./scripts/test-ios.sh
  ./scripts/test-ios.sh -k profiles
  ./scripts/test-ios.sh --device YOUR_SIMULATOR_UDID -x
  ./scripts/test-ios.sh --device FIRST_UDID --peer-device SECOND_UDID -k peer

Select exactly one, two or three devices with --single-device, --two-device or --three-device.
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
test_platform=ios
source scripts/lib/test-slots.sh
source scripts/lib/test-selection.sh
read_device_selection ${pytest_args[@]+"${pytest_args[@]}"}
platform_device_count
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
    if ! stop_slots && [[ "$result" == 0 ]]; then result=1; fi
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

progress '[1/6] Checking prerequisites...'
[[ "$(uname -s)" == Darwin ]] || { printf 'ERROR: This launcher requires macOS.\n' >&2; exit 1; }
for tool in python3 xcrun xcodebuild; do
    command -v "$tool" >/dev/null || { printf 'ERROR: Missing required command: %s\n' "$tool" >&2; exit 1; }
done
python3 -c 'import sys; sys.exit("Python 3.11 or newer is required.") if sys.version_info < (3, 11) else None'
mkdir -p build/test-logs
logs="$(mktemp -d "$project_root/build/test-logs/run.XXXXXX")"
run_logged 'Xcode check' "$logs/xcode.log" xcodebuild -version

step="Python setup"
progress '[2/6] Preparing Python environment and dependencies...'
venv="${PEERS_TEST_VENV:-$project_root/tests/.venv}"
if [[ ! -x "$venv/bin/python" ]]; then
    run_logged 'Virtual environment setup' "$logs/venv.log" python3 -m venv "$venv"
fi
python="$venv/bin/python"
run_logged 'Dependency installation' "$logs/dependencies.log" \
    "$python" -m pip install --disable-pip-version-check -r tests/requirements.txt

step="Debug app build"
progress '[3/6] Building the Debug app (the first build can take several minutes)...'
derived_data="$project_root/build/http-tests"
source scripts/lib/mobile-build.sh
run_logged 'Debug build' "$logs/build.log" ios_simulator_build "$derived_data" 'generic/platform=iOS Simulator'

step="simulator setup"
# The interoperability runner keeps setup/cleanup here and supplies a callback.
simulator_count="$device_count"
if [[ "$skip_onward_propagation" == 1 && "$simulator_count" == 3 ]]; then simulator_count=2; fi
progress "[4/6] Selecting and booting $simulator_count simulators..."
requested=("$requested_device" "$requested_peer_device" "$requested_third_device")
start_slots "${requested[@]:0:simulator_count}"
device="${devices[0]}"
peer_device="${devices[1]:-}"
third_device="${devices[2]:-}"

step="app installation"
progress '[5/6] Installing the Debug app...'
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
progress '[6/6] Running shared HTTP tests...'
"$python" -u -m pytest -c tests/pyproject.toml tests --ignore=tests/infrastructure -v --tb=short \
    ${pytest_args[@]+"${pytest_args[@]}"} --ios-device "$device" 2>&1 | tee "$logs/pytest.log"
