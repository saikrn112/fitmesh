# Sourced by the other scripts. Points at JDK 17 + Android SDK unless already set.
# Defaults match the user-local install (~/.local/share/fitmesh-tools, ~/Library/Android/sdk).
_fm_jdk="$HOME/.local/share/fitmesh-tools/jdk-17/Contents/Home"
if [ -z "${JAVA_HOME:-}" ] && [ -x "$_fm_jdk/bin/java" ]; then export JAVA_HOME="$_fm_jdk"; fi
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
if [ -n "${JAVA_HOME:-}" ]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
FM_PKG="org.fitmesh.app"
FM_ACTIVITY="$FM_PKG/.MainActivity"
FM_TAG="FitMesh"
FM_APK="android/app/build/outputs/apk/debug/app-debug.apk"
