#!/usr/bin/env bash
# Prepare one device per platform using the existing setup and cleanup scripts.
# Compatible with macOS Bash 3.2.
set -Eeuo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"
runner="$project_root/scripts/test_interoperability.sh"
active_pid=""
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
    if [[ -n "$active_pid" ]]; then
        stop_tree "$active_pid"
        wait "$active_pid" 2>/dev/null
    fi
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Setup callbacks execute while the parent script still owns its device lifecycle.
case "${PEERS_INTEROPERABILITY_STAGE:-}" in
    android)
        export PEERS_INTEROPERABILITY_IOS_DEVICE="$1"
        shift
        android_args=()
        [[ -z "${PEERS_INTEROPERABILITY_ANDROID_DEVICE:-}" ]] || android_args+=(--device "$PEERS_INTEROPERABILITY_ANDROID_DEVICE")
        [[ "${PEERS_INTEROPERABILITY_ACCEPT_LICENSES:-0}" == 0 ]] || android_args+=(--accept-sdk-licenses)
        PEERS_INTEROPERABILITY_STAGE=pytest PEERS_TEST_AFTER_SETUP="$runner" \
            "$project_root/scripts/test-android.sh" ${android_args[@]+"${android_args[@]}"} -- "$@" &
        active_pid=$!
        wait "$active_pid"
        active_pid=""
        exit 0 ;;
    pytest)
        android_device="$1"
        shift
        logs="$(mktemp -d "$project_root/build/test-logs/interoperability.XXXXXX")"
        printf '\nRunning two-device iOS–Android communication tests. Logs: %s\n' "$logs"
        "${PEERS_TEST_VENV}/bin/python" -u -m pytest -c tests/pyproject.toml tests --ignore=tests/infrastructure \
            -v --tb=short "$@" --interoperability \
            --platform ios --peer-platform android \
            --ios-device "$PEERS_INTEROPERABILITY_IOS_DEVICE" \
            --android-peer-device "$android_device" 2>&1 | tee "$logs/pytest.log"
        exit 0 ;;
esac

ios_args=()
pytest_args=()
export PEERS_INTEROPERABILITY_ANDROID_DEVICE=""
export PEERS_INTEROPERABILITY_ACCEPT_LICENSES=0
while (($#)); do
    case "$1" in
        --help|-h)
            cat <<'HELP'
Usage: ./scripts/test_interoperability.sh [--ios-device UDID] [--android-device SERIAL]
                                        [--accept-sdk-licenses] [-- pytest options]

Builds and installs the Debug apps on one iOS simulator and one Android device,
then runs only shared two-device communication tests. Devices are selected and
booted automatically unless specified. Three-device and single-device tests are
excluded. Stops the automatic slots and leaves explicit devices running.

Requires the prerequisites of test-ios.sh and test-android.sh. Run serially with
other device suites. Additional arguments filter the communication tests.
HELP
            exit 0 ;;
        --ios-device|--android-device)
            if (($# < 2)) || [[ -z "$2" ]]; then
                printf 'ERROR: %s requires a device identifier.\n' "$1" >&2
                exit 2
            fi
            if [[ "$1" == --ios-device ]]; then
                ios_args+=(--device "$2")
            else
                export PEERS_INTEROPERABILITY_ANDROID_DEVICE="$2"
            fi
            shift 2 ;;
        --accept-sdk-licenses) export PEERS_INTEROPERABILITY_ACCEPT_LICENSES=1; shift ;;
        --) shift; pytest_args+=("$@"); break ;;
        *) pytest_args+=("$1"); shift ;;
    esac
done
export PEERS_TEST_VENV="${PEERS_TEST_VENV:-$project_root/tests/.venv-interoperability}"
export PEERS_TEST_DEVICE_COUNT=1
PEERS_INTEROPERABILITY_STAGE=android PEERS_TEST_AFTER_SETUP="$runner" \
    "$project_root/scripts/test-ios.sh" ${ios_args[@]+"${ios_args[@]}"} -- ${pytest_args[@]+"${pytest_args[@]}"} &
active_pid=$!
wait "$active_pid"
active_pid=""
