# FitMesh — Physical-device development loop

Build, install, exercise and debug the Android collector directly on a consenting participant's real phone over ADB. No emulator. Treat the phone as production and keep it supervised.

```text
Modify code -> build.sh -> install.sh (adb install -r) -> launch
      ^                                                   |
      |                                                   v
      +-- diagnose <- logs.sh / hc_status.sh <- sync_now.sh
```

## One-time setup

- **JDK 17 + Android SDK** (platforms 35 and 36, build-tools 35). `scripts/env.sh` uses `$JAVA_HOME`/`$ANDROID_HOME` if set, otherwise a user-local JDK at `~/.local/share/fitmesh-tools/jdk-17` and the SDK at `~/Library/Android/sdk`. Android Studio's bundled JDK works too (`export JAVA_HOME=...`).
- **adb**: `brew install android-platform-tools` (or the SDK's `platform-tools`).
- **Firebase config**: download `google-services.json` for package `org.fitmesh.app` from the Firebase console into `android/app/`. It is git-ignored; never commit it.
- **Debug keystore**: the first build creates `~/.android/debug.keystore`. Back it up. Losing it means the next install needs an uninstall, which creates a new anonymous UID (a new device identity that has to be approved again).
- **Phone**: enable Developer options (tap Build number 7 times) → USB debugging. Approve the Mac's key when prompted. Wireless debugging also works (`adb pair` / `adb connect`).

## Scripts

All live in `scripts/`, use `set -euo pipefail` and target exactly one device.

| Script | What it does |
| --- | --- |
| `device.sh` | Source it. Requires exactly one authorized device, exports `ANDROID_SERIAL`, and refuses 0 or >1 devices. |
| `build.sh` | `./gradlew :app:assembleDebug` (checks for `google-services.json`). |
| `install.sh` | `adb install -r` (never uninstalls or clears data), then launches `MainActivity`. |
| `logs.sh [N]` | Last N lines of `adb logcat --pid=<app pid> -d`, tag `FitMesh` only. Never full device logs. |
| `hc_status.sh` | Brings the app to the front and prints its `hc_status` line: HC SDK status and permission booleans, plus approval. |
| `sync_now.sh` | Debug builds only: starts `MainActivity` with extra `org.fitmesh.app.debug.SYNC_NOW`, which runs the manual (foreground) sync, then waits for `sync ok` / `sync error code=...`. |
| `fake_data.sh seed\|clear` | Debug builds, **developer phones only**: writes 7 days of obviously synthetic steps (1000, 1111, …) and sleep (23:00–07:00) into Health Connect, or deletes them. Uses fixed client record IDs, so only these records are removed. The app also has DEBUG buttons for the same thing. |
| `loop.sh` | build → install → launch → wait → hc status + log summary. |
| `test_rules.sh` | Firestore rules tests on the local emulator (`firebase-tools` via npx, project `demo-fitmesh`). |

Typical iteration:

```bash
scripts/loop.sh          # build, install in place, launch, summary
scripts/sync_now.sh      # manual sync; prints counts or an error code
scripts/logs.sh 60       # more context if needed
```

Logs contain only safe codes, permission booleans and document **counts**. They never contain step counts or sleep times. Debug builds also log the full anonymous UID, so the operator can create `devices/{uid}`.

## Operator dashboard (Mac app)

`mac/` is a self-contained native SwiftUI + Swift Charts app (macOS 14+). It has no dependencies: it signs in with Google in the system browser (loopback + PKCE), exchanges that for a Firebase session over REST, keeps the refresh token in the Keychain, and reads Firestore **through the security rules** as the admin (`ADMIN_UID`). It shows each device's health and status, daily steps, and sleep (stage totals, plus a timeline at real clock times), along with phones waiting for approval.

One-time setup:
1. Firebase: add a **Web app** (for its `apiKey`) and enable the **Google** sign-in provider.
2. Google Cloud → Credentials: create an **OAuth client ID** of type **Desktop app**, then add its client ID to Firebase → Authentication → Google → *Safelist client IDs from external projects*.
3. Copy `mac/config.example.json` to `mac/config.json` (git-ignored) and fill in the values. They're public client identifiers; the rules are what protect the data.
4. Sign in once. If the account isn't the admin yet, the app shows its UID: put that in `firestore.rules` (`isAdmin`) and publish.

```bash
mac/scripts/build_app.sh --install   # -> mac/dist/FitMesh.app + FitMesh-<ver>.zip; copy to ~/Applications
```

Signing: Developer ID (notarized when `FITMESH_NOTARY_PROFILE` is set) > Apple Development > ad-hoc. Without Developer ID, other Macs need a right-click → Open the first time.

## First-run acceptance (manual steps are human-only)

1. `scripts/loop.sh`. Build and install succeed.
2. On the phone: tap **Agree and register**. Note the 8-character Phone ID.
3. In the Firebase console, create `devices/{full uid}` = `{enabled: true, metrics: ["steps","sleep"], label: "..."}`. Find the full UID in `enrollments` (match the suffix) or in the debug log line `debug uid=`.
4. On the phone: tap **Grant health permissions** and approve steps, sleep, background and history. A human must approve. Never use `pm grant`.
5. `scripts/sync_now.sh` → expect `sync ok stepsDocs=N sleepDocs=M`. In Firestore, `devices/{uid}/status/current` should have a recent `heartbeat` and `lastSuccessfulUpload` and no `lastError`.
6. Periodic work: `adb -s "$ANDROID_SERIAL" shell dumpsys jobscheduler | grep -A3 org.fitmesh.app`.

## Error codes (`status/current.lastError`)

`NOT_APPROVED`, `HC_UNAVAILABLE`, `PERMISSION_MISSING`, `BG_PERMISSION_MISSING` (periodic run without background access), `FIRESTORE_DENIED`, `READ_FAILED`, `NETWORK_TIMEOUT`, `NETWORK_UNAVAILABLE`, `UPLOAD_FAILED`, `UNEXPECTED`. On-device only (no UID to write status): `AUTH_MISSING`.

## Backing up secrets

Git-ignored secrets (`google-services.json`, `mac/config.json`, `~/.android/debug.keystore`, the OAuth client file) go into one AES-256 encrypted disk image. You choose the password; keep it in your password manager.

```bash
scripts/backup_secrets.sh               # -> ~/Personal/important_docs/apps/FitMesh/FitMesh-secrets-<date>.dmg
scripts/restore_secrets.sh <file>.dmg   # on a new Mac, after cloning; never overwrites without --force
```

Re-run the backup whenever one of these files changes.

## Rules

Never uninstall, clear app data, reboot, change device settings, touch other apps or grant permissions via adb. Never capture unrestricted logs, screenshots or UI dumps containing health data. Keep `google-services.json`, keystores, logs and screenshots out of Git.

## End of development

Turn off USB/wireless debugging and revoke the debugging authorizations on the phone. Exempt FitMesh **and** the Fitbit / Google Health app from battery optimization. A passing smoke test does not prove long-term background reliability; reboot, Doze and battery restrictions still need testing over days.
