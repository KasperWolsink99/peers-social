#!/usr/bin/env bash
# Opt-in build/install/run entrypoint; pytest's Android launcher never builds.
# Compatible with macOS Bash 3.2.
set -Eeuo pipefail

usage() {
    cat <<'HELP'
Usage: ./scripts/test-android.sh [--device ADB_SERIAL] [--peer-device ADB_SERIAL] [--third-device ADB_SERIAL] [--accept-sdk-licenses] [pytest options]

Prepares Python and Android SDK packages, selects a running emulator or creates
and boots three peers_api35 emulators as needed, installs the Debug APK on each,
and runs the full shared suite.
Shuts down only emulators it started. Device options select already-online
emulators or phones instead. Run serially; do not interact with Peers during tests.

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
pytest_args=()
while (($#)); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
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
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"
step="prerequisite checks"
logs=""
active_pid=""
emulator_pids=()
devices=()
device=""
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
    for emulator_pid in ${emulator_pids[@]+"${emulator_pids[@]}"}; do
        progress 'Stopping an emulator started by this script...'
        kill -TERM "$emulator_pid" 2>/dev/null
        wait "$emulator_pid" 2>/dev/null
    done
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
# Consume all jenv output: early pipe closure triggers SIGPIPE under pipefail.
# Ask jenv for a registered Java 17 without changing its global selection.
if command -v jenv >/dev/null; then
    java_version="$(jenv versions --bare | awk '/^17([.]|$)/ && !found {print; found=1}')"
    [[ -n "$java_version" ]] || fail 'Register JDK 17 with jenv add /path/to/jdk17.'
    export JAVA_HOME="$(JENV_VERSION="$java_version" jenv prefix)"
    export JENV_VERSION="$java_version"
fi
if [[ -n "${JAVA_HOME:-}" ]]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
command -v java >/dev/null || fail 'JDK 17 is required.'
java_info="$(java -version 2>&1)"
[[ "$java_info" == *'version "17.'* ]] || fail 'Select JDK 17 before running this script.'
# Discover conventional SDK installations even when the shell has no Android paths.
sdk=""
# Gradle prioritizes local.properties, so use the same SDK when it is present.
if [[ -f android/local.properties ]]; then
    sdk="$(awk '/^sdk[.]dir=/ && !found {sub(/^sdk[.]dir=/, ""); print; found=1}' android/local.properties)"
fi
sdk="${sdk:-${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}}"
if [[ -z "$sdk" ]]; then
    for candidate in "$HOME/Library/Android/sdk" "$HOME/Android/Sdk" /opt/homebrew/share/android-commandlinetools /usr/local/share/android-commandlinetools; do
        if [[ -d "$candidate/cmdline-tools" ]]; then sdk="$candidate"; break; fi
    done
fi
[[ -n "$sdk" && -d "$sdk" ]] || fail 'Install Android SDK command-line tools and set ANDROID_HOME. See --help.'
export ANDROID_HOME="$sdk"
export ANDROID_SDK_ROOT="$sdk"
export PATH="$sdk/platform-tools:$sdk/emulator:$sdk/cmdline-tools/latest/bin:$PATH"
for tool in sdkmanager avdmanager; do
    command -v "$tool" >/dev/null || fail "Missing $tool. Install Android SDK command-line tools; see --help."
done
# New command-line tools may require a newer Java than Gradle. Resolve it via jenv.
sdk_java_home="${JAVA_HOME:-}"
if command -v jenv >/dev/null; then
    sdk_java_version="$(jenv versions --bare | awk '/^21([.]|$)/ && !found {print; found=1}')"
    if [[ -n "$sdk_java_version" ]]; then
        sdk_java_home="$(JENV_VERSION="$sdk_java_version" jenv prefix)"
    fi
fi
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
adb devices > "$logs/devices.txt"
# The interoperability runner prepares only the primary device.
requested_devices=("$requested_device")
if [[ "${PEERS_TEST_DEVICE_COUNT:-3}" != 1 ]]; then
    requested_devices+=("$requested_peer_device" "$requested_third_device")
fi
# Reserve all explicit choices before selecting automatic devices.
for requested in "${requested_devices[@]}"; do
    [[ -z "$requested" ]] && continue
    [[ "$(adb -s "$requested" get-state 2>/dev/null || true)" == device ]] || fail "Device $requested is not online."
    for selected in ${devices[@]+"${devices[@]}"}; do
        [[ "$selected" != "$requested" ]] || fail 'Select three distinct devices.'
    done
    devices+=("$requested")
done
devices=()
index=0
for requested in "${requested_devices[@]}"; do
    index=$((index + 1))
    emulator_pid=""
    device="$requested"
    if [[ -z "$device" ]]; then
        while read -r candidate state rest; do
            [[ "$candidate" == emulator-* && "$state" == device ]] || continue
            available=1
            for reserved in "${requested_devices[@]}" ${devices[@]+"${devices[@]}"}; do
                if [[ "$candidate" == "$reserved" ]]; then available=0; fi
            done
            if [[ "$available" == 1 ]]; then device="$candidate"; break; fi
        done < "$logs/devices.txt"
        if [[ -z "$device" ]]; then
            [[ -x "$sdk/emulator/emulator" && -d "$sdk/system-images/android-35/google_apis/$abi" ]] || fail 'Emulator packages were not installed. Rerun with --accept-sdk-licenses.'
            avd="peers_api35_$index"
            "$sdk/emulator/emulator" -list-avds > "$logs/avds.txt"
            if ! grep -Fxq "$avd" "$logs/avds.txt"; then
                printf 'no\n' > "$logs/avd-answer.txt"
                run_logged 'Virtual device creation' "$logs/avd-create-$index.log" env JAVA_HOME="$sdk_java_home" avdmanager create avd --name "$avd" --package "$image" < "$logs/avd-answer.txt"
            fi
        port="$(python3 - <<'PORTS'
import socket
for port in range(5554, 5683, 2):
    sockets = [socket.socket(), socket.socket()]
    try:
        for sock, number in zip(sockets, (port, port + 1)):
            sock.bind(('127.0.0.1', number))
        print(port)
        break
    except OSError:
        pass
    finally:
        for sock in sockets:
            sock.close()
else:
    raise SystemExit('No available emulator port pair.')
PORTS
)"
            device="emulator-$port"
            "$sdk/emulator/emulator" -avd "$avd" -port "$port" -no-window -no-boot-anim > "$logs/emulator-$index.log" 2>&1 &
            emulator_pid=$!
            emulator_pids+=("$emulator_pid")
        fi
    fi
    devices+=("$device")
    printf '  Using %s.\n' "$device"
    deadline=$((SECONDS + 300))
    next_update=$((SECONDS + 15))
    while [[ "$(adb -s "$device" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)" != 1 ]]; do
        if [[ -n "$emulator_pid" ]] && ! kill -0 "$emulator_pid" 2>/dev/null; then
            tail -n 60 "$logs/emulator-$index.log" >&2
            fail 'Emulator exited before Android finished booting.'
        fi
        ((SECONDS < deadline)) || fail "Timed out waiting for $device to boot."
        if ((SECONDS >= next_update)); then
            printf '  Waiting for %s to finish booting...\n' "$device"
            next_update=$((SECONDS + 15))
        fi
        sleep 2
    done
done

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
run_logged 'Debug build' "$logs/build.log" ./android/gradlew -p android :app:assembleDebug
for device in "${devices[@]}"; do
    run_logged "APK installation on $device" "$logs/install-$device.log" adb -s "$device" install -r android/app/build/outputs/apk/debug/app-debug.apk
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
progress '[6/6] Running the full shared suite on three Android devices...'
"$python" -u -m pytest -c tests/pyproject.toml tests \
    -v --tb=short ${pytest_args[@]+"${pytest_args[@]}"} \
    --platform android --android-device "${devices[0]}" \
    --android-peer-device "${devices[1]}" --android-third-device "${devices[2]}" 2>&1 | tee "$logs/pytest.log"
