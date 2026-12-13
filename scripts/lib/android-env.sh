# Sourced from the repository root by Android build and test scripts.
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
source scripts/lib/android-sdk.sh
