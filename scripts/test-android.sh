#!/usr/bin/env bash
# Opt-in build/install/run entrypoint; pytest's Android launcher never builds.
# Compatible with macOS Bash 3.2.
set -Eeuo pipefail

usage() {
    cat <<'HELP'
Usage: ./scripts/test-android.sh [--single-device] [--device ADB_SERIAL] [--peer-device ADB_SERIAL] [--third-device ADB_SERIAL] [--accept-sdk-licenses] [pytest options]

Prepares Python and Android SDK packages, starts three dedicated emulators,
installs the Debug APK, runs the suite and stops the dedicated slots.
Device options select already-online emulators or phones instead.

Use --single-device to prepare one device and run only one-device app scenarios.
Requires Python 3.11+, JDK 17 (jenv supported), and Android SDK command-line tools.
On macOS: brew install --cask android-commandlinetools
First-time SDK license acceptance: add --accept-sdk-licenses, or run sdkmanager --licenses.
Additional arguments are forwarded to pytest. Logs are saved in build/test-logs.
HELP
}

requested_device=""
requested_peer_device=""
requested_third_device=""
accept_licenses=0
single_device=0
pytest_args=()
while (($#)); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --single-device) single_device=1; pytest_args+=("$1"); shift ;;
        --device)
            if (($# < 2)) || [[ -z "$2" ]]; then
                printf 'ERROR: --device requires an ADB serial.\n' >&2; exit 2
            fi
            requested_device="$2"; shift 2 ;;
        --peer-device|--third-device)
            option="$1"
            if (($# < 2)) || [[ -z "$2" ]]; then
                printf 'ERROR: %s requires an ADB serial.\n' "$option" >&2; exit 2
            fi
            if [[ "$option" == --peer-device ]]; then requested_peer_device="$2"; else requested_third_device="$2"; fi
            shift 2 ;;
        --accept-sdk-licenses) accept_licenses=1; shift ;;
        --) shift; pytest_args+=("$@"); break ;;
        *) pytest_args+=("$1"); shift ;;
    esac
done
if [[ "$single_device" == 1 ]]; then
    if [[ -n "$requested_peer_device" || -n "$requested_third_device" || -n "${PEERS_TEST_AFTER_SETUP:-}" ]]; then
        echo 'ERROR: --single-device cannot be combined with peer devices or interoperability.' >&2
        exit 2
    fi
    PEERS_TEST_DEVICE_COUNT=1
fi

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"
step="prerequisite checks"
logs=""
test_platform=android
source scripts/lib/test-slots.sh
active_pid=""
started_at=$SECONDS
progress() { printf '\n[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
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
run_logged() {
    local label="$1" logfile="$2" result elapsed=0
    shift 2
    printf '  Log: %s\n' "$logfile"
    "$@" <&0 > "$logfile" 2>&1 &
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
        printf 'ERROR: %s failed (exit %s). Last log lines:\n' "$label" "$result" >&2
        tail -n 60 "$logfile" >&2
        return "$result"
    fi
}

progress '[1/6] Checking Python, Java and SDK tools...'
command -v python3 >/dev/null || fail 'Python 3.11+ is required.'
python3 -c 'import sys; sys.exit("Python 3.11+ is required") if sys.version_info < (3, 11) else None'
source scripts/lib/android-env.sh
for tool in sdkmanager avdmanager; do
    command -v "$tool" >/dev/null || fail "Missing $tool. Install Android SDK command-line tools; see --help."
done
mkdir -p build/test-logs
logs="$(mktemp -d "$project_root/build/test-logs/android.XXXXXX")"

step="SDK setup"
progress '[2/6] Preparing Android SDK packages...'
if [[ "$accept_licenses" == 1 ]]; then
    # Finite input avoids SIGPIPE from yes under pipefail.
    python3 -c 'print("y\n" * 100)' > "$logs/license-answers.txt"
    run_logged 'SDK licenses' "$logs/licenses.log" env JAVA_HOME="$sdk_java_home" sdkmanager --sdk_root="$sdk" --licenses < "$logs/license-answers.txt"
fi
packages=()
[[ -d "$sdk/platform-tools" ]] || packages+=(platform-tools)
[[ -d "$sdk/platforms/android-35" ]] || packages+=('platforms;android-35')
[[ -d "$sdk/build-tools/35.0.0" ]] || packages+=('build-tools;35.0.0')
if [[ -z "$requested_device" ]] || { [[ "${PEERS_TEST_DEVICE_COUNT:-3}" != 1 ]] && [[ -z "$requested_peer_device" || -z "$requested_third_device" ]]; }; then
    case "$(uname -m)" in
        arm64|aarch64) abi=arm64-v8a ;;
        x86_64) abi=x86_64 ;;
        *) fail 'Unsupported emulator host architecture; use --device with a connected phone.' ;;
    esac
    image="system-images;android-35;google_apis;$abi"
    [[ -x "$sdk/emulator/emulator" ]] || packages+=(emulator)
    [[ -d "$sdk/system-images/android-35/google_apis/$abi" ]] || packages+=("$image")
fi
if ((${#packages[@]})); then
    run_logged 'SDK installation' "$logs/sdk-install.log" env JAVA_HOME="$sdk_java_home" sdkmanager --sdk_root="$sdk" "${packages[@]}" < /dev/null
    # sdkmanager can exit successfully even when licenses prevent installation.
    [[ -d "$sdk/platforms/android-35" && -d "$sdk/build-tools/35.0.0" && -x "$sdk/platform-tools/adb" ]] || fail 'SDK packages were not installed. Rerun with --accept-sdk-licenses; see SDK installation log.'
fi
command -v adb >/dev/null || fail 'SDK platform-tools installation is incomplete.'

step="device setup"
progress "[3/6] Selecting and preparing ${PEERS_TEST_DEVICE_COUNT:-3} Android devices..."
run_logged 'ADB startup' "$logs/adb.log" adb start-server
requested=("$requested_device" "$requested_peer_device" "$requested_third_device")
start_slots "${requested[@]:0:${PEERS_TEST_DEVICE_COUNT:-3}}"

step="Python setup"
progress '[4/6] Preparing shared Python environment...'
venv="${PEERS_TEST_VENV:-$project_root/tests/.venv}"
if [[ ! -x "$venv/bin/python" ]]; then
    run_logged 'Python environment' "$logs/venv.log" python3 -m venv "$venv"
fi
python="$venv/bin/python"
run_logged 'Python dependencies' "$logs/dependencies.log" "$python" -m pip install --disable-pip-version-check -r tests/requirements.txt

step="Debug build and installation"
progress '[5/6] Building and installing the Android Debug APK...'
source scripts/lib/mobile-build.sh
resolve_version
run_logged 'Debug build' "$logs/build.log" android_gradle :app:assembleDebug
# A branch switch can lower the Git-derived version code on a reused device.
for device in "${devices[@]}"; do
    run_logged "APK installation on $device" "$logs/install-$device.log" adb -s "$device" install -r -d android/app/build/outputs/apk/debug/app-debug.apk
done

if [[ -n "${PEERS_TEST_AFTER_SETUP:-}" ]]; then
    step="interoperability tests"
    "$PEERS_TEST_AFTER_SETUP" "$device" ${pytest_args[@]+"${pytest_args[@]}"} &
    active_pid=$!
    wait "$active_pid"
    active_pid=""
    exit 0
fi

step="shared application tests"
progress "[6/6] Running shared tests on ${#devices[@]} Android device(s)..."
if ((${#devices[@]} >= 2)); then pytest_args+=(--android-peer-device "${devices[1]}"); fi
if ((${#devices[@]} >= 3)); then pytest_args+=(--android-third-device "${devices[2]}"); fi
"$python" -u -m pytest -c tests/pyproject.toml tests --ignore=tests/infrastructure \
    -v --tb=short ${pytest_args[@]+"${pytest_args[@]}"} \
    --platform android --android-device "${devices[0]}" 2>&1 | tee "$logs/pytest.log"
