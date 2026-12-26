#!/usr/bin/env bash
# Compatible with macOS Bash 3.2.
set -euo pipefail

usage() {
    cat <<'HELP'
Usage: ./scripts/build.sh [--android | --ios] [--release [--signed]] [--clean]

Defaults to both platforms, Debug APK and simulator app.
  --release  Build a release APK, AAB and device archive, unsigned by default.
  --signed   Sign Android releases with PEERS_* credentials and export an
             App Store IPA with Xcode automatic signing. See README.md.
  --clean    Clean native build products before building.
Outputs go to dist/<platform>/<debug|release>/. No uploads or installation.
HELP
}
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

platform=both
mode=debug
signed=0
clean=0
for arg in "$@"; do
    case "$arg" in
        --android|--ios)
            [[ "$platform" == both ]] || fail 'Choose only one platform.'
            platform="${arg#--}" ;;
        --release) mode=release ;;
        --signed) signed=1 ;;
        --clean) clean=1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; fail "Unknown option: $arg" ;;
    esac
done
[[ "$signed" == 0 || "$mode" == release ]] || fail '--signed requires --release.'

cd "$(dirname "$0")/.."
source scripts/lib/mobile-build.sh
if [[ "$platform" != android ]]; then
    xcodebuild -version >/dev/null || fail 'Full Xcode is required for iOS. Use --android for Android only.'
fi
if [[ "$platform" != ios ]]; then
    source scripts/lib/android-env.sh
    if [[ "$signed" == 1 ]]; then
        for key in PEERS_KEYSTORE PEERS_STORE_PASSWORD PEERS_KEY_ALIAS PEERS_KEY_PASSWORD; do
            [[ -n "${!key:-}" ]] || fail "Set $key for signed Android builds."
        done
        [[ "$PEERS_KEYSTORE" == /* && -f "$PEERS_KEYSTORE" && -r "$PEERS_KEYSTORE" ]] ||
            fail 'PEERS_KEYSTORE must be an absolute path to a readable keystore.'
    fi
fi
if [[ "$(git rev-parse --is-shallow-repository)" == true ]]; then
    [[ "$signed" == 0 ]] || fail 'Signed builds require full history. Run git fetch --unshallow --tags.'
    printf 'Warning: shallow checkout, version and build number reflect only local history.\n' >&2
fi
resolve_version
name="Peers-$display_version"
if [[ "$mode" == debug ]]; then
    name="$name-debug"
elif [[ "$signed" == 0 ]]; then
    name="$name-unsigned"
    printf 'Unsigned release artifacts cannot be installed directly. Use --signed for distribution.\n'
fi

artifacts=()
collect() {
    local source_path="$1" destination="$2"
    [[ -e "$source_path" ]] || fail "Missing build product: $source_path"
    mkdir -p "$(dirname "$destination")"
    if [[ -d "$source_path" ]]; then
        rm -rf -- "$destination"
        ditto "$source_path" "$destination"
    else
        cp "$source_path" "$destination"
    fi
    artifacts+=("$destination")
}

build_android() {
    local out="dist/android/$mode" products=android/app/build/outputs
    local apk=app-release-unsigned.apk
    local tasks=()
    if [[ "$clean" == 1 ]]; then tasks+=(:app:clean); fi
    if [[ "$mode" == debug ]]; then
        tasks+=(:app:assembleDebug)
        android_gradle "${tasks[@]}"
        collect "$products/apk/debug/app-debug.apk" "$out/$name.apk"
    else
        if [[ "$signed" == 1 ]]; then
            tasks+=(-PpeersSignRelease=true)
            apk=app-release.apk
        fi
        tasks+=(:app:assembleRelease :app:bundleRelease)
        android_gradle "${tasks[@]}"
        collect "$products/apk/release/$apk" "$out/$name.apk"
        collect "$products/bundle/release/app-release.aab" "$out/$name.aab"
    fi
}

build_ios() {
    local out="dist/ios/$mode" derived="$PWD/build/ios-$mode"
    local archive="$derived/Peers.xcarchive" export_dir="$derived/export"
    local signing=CODE_SIGNING_ALLOWED=NO
    unset PEERS_KEYSTORE PEERS_STORE_PASSWORD PEERS_KEY_ALIAS PEERS_KEY_PASSWORD
    if [[ "$clean" == 1 ]]; then rm -rf -- "$derived"; fi
    if [[ "$mode" == debug ]]; then
        ios_simulator_build "$derived" 'generic/platform=iOS Simulator'
        collect "$derived/Build/Products/Debug-iphonesimulator/Peers.app" "$out/$name.app"
    else
        if [[ "$signed" == 1 ]]; then signing=-allowProvisioningUpdates; fi
        ios_build -scheme Peers -configuration Release -destination 'generic/platform=iOS' \
            -derivedDataPath "$derived" -archivePath "$archive" "$signing" archive
        collect "$archive" "$out/$name.xcarchive"
        if [[ "$signed" == 1 ]]; then
            rm -rf -- "$export_dir"
            xcodebuild -exportArchive -archivePath "$archive" -exportPath "$export_dir" \
                -exportOptionsPlist scripts/lib/ExportOptions.plist -allowProvisioningUpdates
            collect "$export_dir/Peers.ipa" "$out/$name.ipa"
        fi
    fi
}

if [[ "$platform" != ios ]]; then build_android; fi
if [[ "$platform" != android ]]; then build_ios; fi
printf '\nBuilt Peers in %ss:\n' "$SECONDS"
du -sh "${artifacts[@]}"
