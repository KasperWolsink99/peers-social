# Shared by the build and test entrypoints. Run from the repository root.
# Prefer an exact tag, including for maintenance releases on older branches.
release_tag() {
    git tag --sort=-version:refname "$@" | awk '
        /^v(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)$/ && !found {print; found=1}'
}

resolve_version() {
    local tag distance revision changes
    tag="$(release_tag --points-at HEAD)"
    if [[ -z "$tag" ]]; then tag="$(release_tag --merged HEAD)"; fi
    build_number="$(git rev-list --count HEAD)"
    revision="$(git rev-parse --short HEAD)"
    if [[ -n "$tag" ]]; then
        version="${tag#v}"
        distance="$(git rev-list --count "refs/tags/$tag..HEAD")"
        display_version="$version"
        if [[ "$distance" != 0 ]]; then
            display_version="$version-dev.$distance+$revision"
        fi
    else
        version=0.0.0
        display_version="0.0.0-dev+$revision"
    fi
    changes="$(git status --porcelain --untracked-files=normal)"
    if [[ -n "$changes" ]]; then
        display_version="$display_version-dirty"
    fi
    printf 'Peers %s (native version %s, build %s)\n' "$display_version" "$version" "$build_number"
}

# Call resolve_version first to stamp Git-derived version values into a build.
# Without it, builds use the static defaults in the project files, which keeps
# test/debug builds incremental across commits.
android_gradle() {
    local version_properties=()
    if [[ -n "${display_version:-}" ]]; then
        version_properties+=("-PpeersVersion=$version" "-PpeersBuild=$build_number"
            "-PpeersDisplayVersion=$display_version")
    fi
    ./android/gradlew -p android ${version_properties[@]+"${version_properties[@]}"} "$@"
}

ios_build() {
    local version_settings=()
    if [[ -n "${display_version:-}" ]]; then
        version_settings+=("MARKETING_VERSION=$version" "CURRENT_PROJECT_VERSION=$build_number"
            "PEERS_DISPLAY_VERSION=$display_version")
    fi
    xcodebuild -project ios/Peers.xcodeproj \
        ${version_settings[@]+"${version_settings[@]}"} "$@"
}

ios_simulator_build() {
    ios_build -scheme PeersSimulator -configuration Debug -destination "$2" -derivedDataPath "$1" CODE_SIGNING_ALLOWED=NO build
}
