#!/usr/bin/env bash
set -eu
cd "$(dirname "${BASH_SOURCE[0]}")/.."
usage() { echo 'Usage: ./scripts/devices.sh start|stop|clean [--android|--ios] [1|2|3]'; }
fail() { echo "$*" >&2; exit 1; }
case "${1:-}" in
    start|stop|clean) ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
case "${2:-}" in
    "") platforms=(ios android) ;;
    --android|--ios) platforms=("${2#--}") ;;
    *) usage >&2; exit 2 ;;
esac
if (( $# > 3 )) || [[ $# == 3 && ! "$3" =~ ^[123]$ ]]; then usage >&2; exit 2; fi

status=0
for platform in "${platforms[@]}"; do
    (
        if [[ "$platform" == android ]]; then
            source scripts/lib/android-sdk.sh
            if [[ -n "$sdk_java_home" ]]; then export JAVA_HOME="$sdk_java_home"; fi
        fi
        exec python3 scripts/lib/test-devices.py "$1" "$platform" "${3:-}"
    ) || status=1
done
exit "$status"
