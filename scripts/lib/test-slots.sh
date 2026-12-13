# Shared by the platform runners. Only automatic slots participate in teardown.
managed_slots=()
devices=()
start_slots() {
    local slot=0 requested identifier previous
    for requested in "$@"; do
        slot=$((slot + 1))
        if [[ -n "$requested" ]]; then
            identifier="$requested"
            if [[ "$test_platform" == android ]]; then
                [[ "$(adb -s "$identifier" get-state)" == device ]] || return 1
            else
                xcrun simctl bootstatus "$identifier"
            fi
        else
            managed_slots+=("$slot")
            identifier="$(scripts/devices.sh start "--$test_platform" "$slot")"
        fi
        for previous in ${devices[@]+"${devices[@]}"}; do
            if [[ "$identifier" == "$previous" ]]; then
                echo "Device selected twice: $identifier" >&2
                return 1
            fi
        done
        devices+=("$identifier")
        echo "  Using $identifier."
    done
}

stop_slots() {
    local slot status=0
    for slot in ${managed_slots[@]+"${managed_slots[@]}"}; do
        scripts/devices.sh stop "--$test_platform" "$slot" || status=1
    done
    return "$status"
}
