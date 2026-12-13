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

# New command-line tools may require a newer Java than Gradle. Resolve it via jenv.
sdk_java_home="${JAVA_HOME:-}"
if command -v jenv >/dev/null; then
    sdk_java_version="$(jenv versions --bare | awk '/^21([.]|$)/ && !found {print; found=1}')"
    if [[ -n "$sdk_java_version" ]]; then
        sdk_java_home="$(JENV_VERSION="$sdk_java_version" jenv prefix)"
    fi
fi
