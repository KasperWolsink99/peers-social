# Inspect the forwarded pytest options before provisioning any devices.
read_device_selection() {
    local option skip_onward=0
    device_selection=""
    for option in "$@"; do
        case "$option" in
            --single-device|--two-device|--three-device)
                if [[ -n "$device_selection" && "$device_selection" != "$option" ]]; then
                    echo "ERROR: $device_selection conflicts with $option." >&2
                    return 2
                fi
                device_selection="$option" ;;
            --skip-onward-propagation) skip_onward=1 ;;
        esac
    done
    if [[ "$device_selection" == --three-device && "$skip_onward" == 1 ]]; then
        echo 'ERROR: --three-device conflicts with --skip-onward-propagation.' >&2
        return 2
    fi
}

platform_device_count() {
    # The mixed runner provisions one device of each platform for a pair.
    if [[ -n "${PEERS_TEST_AFTER_SETUP:-}" ]]; then
        if [[ -n "$device_selection" && "$device_selection" != --two-device ]]; then
            echo "ERROR: $device_selection conflicts with interoperability." >&2
            return 2
        fi
        device_count=1
    else
        case "$device_selection" in
            --single-device) device_count=1 ;;
            --two-device) device_count=2 ;;
            *) device_count=3 ;;
        esac
    fi
    if [[ "$device_count" == 1 && -n "$requested_peer_device" ]] ||
       [[ "$device_count" != 3 && -n "$requested_third_device" ]]; then
        echo "ERROR: Too many devices supplied for the selected scenarios." >&2
        return 2
    fi
}
