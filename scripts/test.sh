#!/usr/bin/env bash
# Run infrastructure once before the concurrent platform suites. Compatible with macOS Bash 3.2.
set -Eeuo pipefail

usage() {
    cat <<'HELP'
Usage: ./scripts/test.sh [--infrastructure] [--android] [--ios] [--interoperability] [--single-device | --two-device | --three-device] [-- pytest options]

By default, checks the Python infrastructure once, then runs Android and iOS
concurrently, followed by interoperability. Suite flags select only those suites.
Use --infrastructure alone to run without mobile SDKs or devices.
Use --single-device, --two-device or --three-device to select cases by device count.
Each selected platform prepares only that many devices. Mixed runs require --interoperability.
Additional arguments are forwarded to each selected platform script.
Each platform uses its own Python environment and devices. Tests within each
platform suite run serially. Requires the prerequisites of the selected scripts.

Examples:
  ./scripts/test.sh
  ./scripts/test.sh --infrastructure
  ./scripts/test.sh --android
  ./scripts/test.sh --ios
  ./scripts/test.sh --single-device --android
  ./scripts/test.sh --two-device --ios
  ./scripts/test.sh --three-device
  ./scripts/test.sh -- -k profiles

For platform-specific device selection or setup options when running both,
use test-android.sh and test-ios.sh directly.
HELP
}

run_infrastructure=0
run_android=0
run_ios=0
run_interoperability=0
suite_args=()
while (($#)); do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --infrastructure) run_infrastructure=1; shift ;;
        --android) run_android=1; shift ;;
        --ios) run_ios=1; shift ;;
        --interoperability) run_interoperability=1; shift ;;
        --) shift; suite_args+=("$@"); break ;;
        *) suite_args+=("$1"); shift ;;
    esac
done
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"
source scripts/lib/test-selection.sh
read_device_selection ${suite_args[@]+"${suite_args[@]}"}
if [[ -n "$device_selection" && "$run_infrastructure" == 1 ]]; then
    echo "ERROR: $device_selection conflicts with --infrastructure." >&2
    exit 2
fi
if [[ -n "$device_selection" && "$device_selection" != --two-device && "$run_interoperability" == 1 ]]; then
    echo "ERROR: $device_selection conflicts with --interoperability." >&2
    exit 2
fi
default_run=0
if [[ "$run_infrastructure" == 0 && "$run_android" == 0 && "$run_ios" == 0 && "$run_interoperability" == 0 ]]; then
    run_android=1
    run_ios=1
    if [[ -z "$device_selection" ]]; then
        default_run=1
        run_infrastructure=1
        run_interoperability=1
    fi
fi

android_pid=""
ios_pid=""
interoperability_pid=""

# Include pytest and its output pipeline, as well as build and emulator processes.
# Children are stopped first; the platform script then performs its own cleanup.
stop_tree() {
    local pid="$1" child
    for child in $(pgrep -P "$pid" || true); do
        stop_tree "$child"
    done
    kill -TERM "$pid" 2>/dev/null || true
}
cleanup() {
    local result=$?
    trap - EXIT INT TERM
    set +e
    if [[ -n "$android_pid" ]]; then
        stop_tree "$android_pid"
        wait "$android_pid" 2>/dev/null
    fi
    if [[ -n "$ios_pid" ]]; then
        stop_tree "$ios_pid"
        wait "$ios_pid" 2>/dev/null
    fi
    if [[ -n "$interoperability_pid" ]]; then
        stop_tree "$interoperability_pid"
        wait "$interoperability_pid" 2>/dev/null
    fi
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ "$run_infrastructure" == 1 ]]; then
    mkdir -p build/test-logs
    logs="$(mktemp -d "$project_root/build/test-logs/infrastructure.XXXXXX")"
    printf 'Running Python infrastructure checks. Logs: %s\n' "$logs"
    python3 -c 'import sys; sys.exit("Python 3.11+ is required") if sys.version_info < (3, 11) else None'
    python="$project_root/tests/.venv/bin/python"
    if [[ ! -x "$python" ]]; then python3 -m venv "$project_root/tests/.venv"; fi
    "$python" -m pip install --disable-pip-version-check -r tests/requirements.txt | tee "$logs/dependencies.log"
    result=0
    "$python" -u -m pytest -c tests/pyproject.toml tests/infrastructure -v --tb=short \
        ${suite_args[@]+"${suite_args[@]}"} 2>&1 | tee "$logs/pytest.log" || result=$?
    # A filter such as -k profiles can select only mobile scenarios.
    if [[ "$result" == 5 && "$default_run" == 1 && ${#suite_args[@]} -gt 0 ]]; then
        printf 'No infrastructure checks matched the filter. Continuing with app tests.\n'
    elif [[ "$result" != 0 ]]; then
        exit "$result"
    fi
    if [[ "$run_android" == 0 && "$run_ios" == 0 && "$run_interoperability" == 0 ]]; then exit 0; fi
fi

if [[ "$run_android" == 1 ]]; then
    printf 'Starting the Android suite...\n'
    PEERS_TEST_VENV="$project_root/tests/.venv-android" \
        "$project_root/scripts/test-android.sh" ${suite_args[@]+"${suite_args[@]}"} &
    android_pid=$!
fi
if [[ "$run_ios" == 1 ]]; then
    printf 'Starting the iOS suite...\n'
    PEERS_TEST_VENV="$project_root/tests/.venv-ios" \
        "$project_root/scripts/test-ios.sh" ${suite_args[@]+"${suite_args[@]}"} &
    ios_pid=$!
fi

android_result=0
ios_result=0
# Always wait for both suites, even if one fails.
if [[ -n "$android_pid" ]]; then
    wait "$android_pid" || android_result=$?
    android_pid=""
fi
if [[ -n "$ios_pid" ]]; then
    wait "$ios_pid" || ios_result=$?
    ios_pid=""
fi

# Reuse devices only after the platform suites have finished and cleaned up.
interoperability_result=0
if [[ "$run_interoperability" == 1 ]]; then
    printf 'Starting iOS–Android interoperability tests...\n'
    "$project_root/scripts/test_interoperability.sh" ${suite_args[@]+"${suite_args[@]}"} &
    interoperability_pid=$!
    wait "$interoperability_pid" || interoperability_result=$?
    interoperability_pid=""
fi

printf '\nSuite results:\n'
if [[ "$run_android" == 1 ]]; then printf '  Android: exit %s\n' "$android_result"; fi
if [[ "$run_ios" == 1 ]]; then printf '  iOS: exit %s\n' "$ios_result"; fi
if [[ "$run_interoperability" == 1 ]]; then printf '  Interoperability: exit %s\n' "$interoperability_result"; fi
if [[ "$android_result" != 0 || "$ios_result" != 0 || "$interoperability_result" != 0 ]]; then exit 1; fi
