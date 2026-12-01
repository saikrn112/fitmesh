# FitMesh — Physical-device AI development loop

## Goal

Use a local AI coding agent on the Mac to build, install, exercise and debug FitMesh directly on a consenting participant's physical Android phone. No emulator is required for this loop. Keep the phone supervised during development.

```text
Modify code -> Gradle build -> ADB install -> Launch
      ^                                      |
      |                                      v
      +-- Diagnose <- logs / UI / tests <- Exercise
```

## One-time setup

Install Android Studio, the Android SDK and JDK 17. Configure the Firebase test project as described in the architecture docs; keep google-services.json and signing credentials out of the repository.

On macOS:

```bash
brew install android-platform-tools scrcpy
```

On the phone, enable Developer options by tapping Build number seven times. Prefer USB debugging with a trusted cable and approve the Mac's debugging key on the phone. Alternatively, on Android 11+ enable Wireless debugging and select Pair device with pairing code. Keep both devices on a trusted local network.

```bash
adb pair PHONE_IP:PAIRING_PORT
adb connect PHONE_IP:DEBUGGING_PORT
adb devices -l
```

The pairing and debugging ports can differ. Set the selected device serial explicitly if multiple devices are connected:

```bash
export ANDROID_SERIAL=DEVICE_SERIAL
scrcpy --serial "$ANDROID_SERIAL"
```

## Iteration commands

From the repository root:

```bash
cd android
# Use the Gradle wrapper once it is added; otherwise use compatible local Gradle.
gradle :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell am start -n org.fitmesh.app/.MainActivity
```

Use the same debug signing identity to preserve the installation and Firebase UID between updates. Do not uninstall or clear app data automatically.

For supervised UI checks:

```bash
adb shell input tap X Y
adb shell uiautomator dump /sdcard/fitmesh-ui.xml
adb pull /sdcard/fitmesh-ui.xml /tmp/fitmesh-ui.xml
adb exec-out screencap -p > /tmp/fitmesh-screen.png
adb shell rm /sdcard/fitmesh-ui.xml
```

Only capture the FitMesh screen after ensuring it contains no personal health data or unrelated notifications. Prefer sanitized test results over screenshots or UI dumps. For app-specific logs, determine the current PID with `adb shell pidof -s org.fitmesh.app`, then use `adb logcat --pid=PID -d`. Filter and redact locally before sharing with an agent. Never dump unrestricted device logs.

## Acceptance loop

1. Verify the selected device and build successfully.
2. Install in place and launch.
3. Verify consent screen, anonymous enrollment and dashboard approval.
4. Obtain Health Connect permissions through the normal user-facing flow, including background access if supported. A human must approve these permissions; never bypass them.
5. Check steps and sleep read success and Firebase acknowledgments using sanitized counts/status or synthetic records. Do not expose actual health measurements to AI.
6. Test remote configuration, duplicate uploads, temporary network interruption and subsequent recovery. Test reboot, permission revocation and updates only with explicit human approval.
7. Diagnose failures, fix code, rebuild and repeat. Stop for human intervention if a sensitive operation or OS prompt is encountered.
8. Record the exact test result, app version, remaining failures and limitations. A passing smoke test does not establish long-term background reliability.

## Prompt for the local coding agent

Build a closed-loop physical Android device development workflow for FitMesh using ADB. Read the design documents first. Use the selected connected physical Android phone, not an emulator.

Implement scripts for building the debug APK, installing updates without clearing data, launching FitMesh, capturing safe app-only UI diagnostics, collecting sanitized application-specific logs, running smoke/integration tests and verifying Health Connect permission status and Firebase upload acknowledgments. Iterate until tests pass or a documented blocker requires human intervention. Commit scripts and code; keep diagnostic artifacts, credentials and personal records out of Git.

Never inspect unrelated apps or files, change unrelated device settings, bypass user consent, grant sensitive permissions silently, delete data, uninstall, reboot or modify network settings without explicit approval. Restrict ADB to the selected device. Use a separate Firebase test project and synthetic data wherever possible.

## End of development

Disable USB/wireless debugging and revoke debugging authorizations when finished. Use Google Play private testing for subsequent distribution and updates. Android background scheduling and Play updates are best-effort and require testing on the actual phone.

## Status

This document describes the intended loop; scripts, build verification and physical-device tests are not yet implemented or completed by this documentation commit.
