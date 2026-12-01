# Publishing FitMesh on Google Play (internal testing)

Goal: participants' phones get updates through the Play Store automatically, with no USB and no taps. Internal testing supports up to 100 testers and isn't publicly listed.

## 1. Create the app

Play Console → **Create app**
- App name: `FitMesh` · Default language: English · **App** · **Free**
- Accept the declarations → **Create app**.

## 2. App signing: use our own key (important)

**Test and release → Setup → App signing** (or you're asked on the first upload). Choose **Use a different key → Export and upload a key from Java keystore**. Download the **PEPK tool** and the **encryption public key** it offers, then run:

```bash
scripts/play_export_key.sh ~/Downloads/pepk.jar ~/Downloads/encryption_public_key.pem
```

Upload the resulting `dist/fitmesh-play-signing-key.zip`. This makes Google sign Play builds with *our* release key, so Play builds and sideloaded `dist/*.apk` builds install over each other without uninstalling.

## 3. Upload the build to Internal testing

**Test and release → Testing → Internal testing → Create new release** → upload `dist/FitMesh-<version>.aab` (from `scripts/build_release.sh`) → release name = version → **Save → Review → Start rollout**.

**Testers** tab → create a list (e.g. "Family") with the **Google accounts signed into the parents' phones** → copy the **opt-in link**.

## 4. App content (Policy → App content)

- **Privacy policy:** URL of `docs/privacy-policy.md` (for example `https://github.com/saikrn112/fitmesh/blob/main/docs/privacy-policy.md` once pushed).
- **Ads:** No ads.
- **App access:** "All functionality is available without special access" isn't quite true: approval is needed. Choose *All or some functionality is restricted* and explain: "Data sharing starts only after the family organizer approves the phone. Reviewers can install, agree, and see the 'Waiting for approval' screen."
- **Target audience:** 18+.
- **Data safety:**
  - Collects: **Health info → Health info** (steps, sleep) and **App activity → Other actions** (sync status). Not shared with third parties. Not sold.
  - Purpose: **App functionality**. Collection is **required** for the app to work. Users can request deletion (via the organizer).
  - Encrypted in transit: **Yes**.
- **Health apps / Health Connect declaration:** declare each permission:
  | Permission | Justification |
  |---|---|
  | READ_STEPS | Shows the participant's daily steps to their family organizer in a private dashboard. |
  | READ_SLEEP | Shows the participant's sleep duration and stages to their family organizer. |
  | READ_HEALTH_DATA_IN_BACKGROUND | Participants are elderly and never open the app; steps and sleep must sync on a schedule without the app open. |
  | READ_HEALTH_DATA_HISTORY | A one-time import of up to two years of past steps and sleep so the organizer can see trends from day one. |
  App category: **Health & fitness / family wellbeing**. No data is used for advertising or sold.

Health Connect permissions are reviewed before the release can go out, even on internal testing. Allow a few days.

## 5. On each parent's phone (once, in person)

1. Open the **opt-in link** while signed in with their Google account → **Become a tester** → **Download it on Google Play** → Install.
2. If an older sideloaded FitMesh is installed and signed with a different key, **uninstall it first** (one time only).
3. Open FitMesh → **Agree and start** → approve the phone in the Mac app → **Allow health access** (turn on every switch).
4. Unattended settings (FitMesh **and** the watch app, e.g. Fitbit):
   - Settings → Apps → *app* → **Battery → Unrestricted**
   - Settings → Apps → *app* → turn **off** "Pause app activity if unused" / "Remove permissions if app is unused"
   - Realme/ColorOS/Xiaomi: also allow **Auto launch** and **background activity** for both apps
5. Play Store → profile → Settings → Network preferences → **Auto-update apps: Over any network** (or Wi-Fi only).

## Updating later

```bash
scripts/build_release.sh   # versionCode rises automatically with each commit
```

Upload the new `.aab` to Internal testing → roll out. Phones update in the background, usually within a day.
