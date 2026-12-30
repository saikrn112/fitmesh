# FitMesh privacy policy

_Last updated: 19 December 2026_

FitMesh is a private app for a single family. A family member (the "organizer") runs it so they can see the daily steps and sleep of relatives who agree to share them (the "participants"). It isn't a commercial service and has no advertising.

## What FitMesh collects

With the participant's explicit consent, and only after the organizer approves their phone, FitMesh reads from **Android Health Connect**:

- **Steps**: daily step totals.
- **Heart rate** (optional): 5-minute averages, shown alongside sleep so the organizer can tell whether the watch was being worn.
- **Sleep**: sleep sessions, their start and end times, sleep stages (awake, light, deep, REM), and which app recorded them (for example, the Fitbit app).

**Medicine and exercise checklist.** The organizer can set up a list of medicines and exercises (names, doses and times) that appears on the participant's phone with reminders. When the participant ticks an item, FitMesh records which item was ticked and when. This is based on what the participant taps; FitMesh doesn't verify it.

**Bloodwork.** The organizer can add results from a participant's lab reports: the date, lab, tests, values and normal ranges. The organizer enters these in the Mac app; they don't come from the phone, and only the organizer's account can read them.

To show whether syncing works, it also records basic app status: when the phone last checked in and uploaded, the app version, which Health Connect permissions are granted, and short error codes. It doesn't collect names, contacts, location, photos, or any other health data.

Data is read for up to the past two years and then kept up to date in the background, because participants aren't expected to open the app.

## Where it goes and who can see it

Data is sent over an encrypted connection to the organizer's private **Google Firebase** project (Cloud Firestore). Security rules allow:

- the participant's phone to write only its own records, and only after approval;
- only the organizer's Google account to read the data.

Data is **never sold, shared with third parties, used for advertising, or used to train AI models**. Google provides the hosting as a service provider under its own terms.

## Your choices

- **Stop sharing:** open FitMesh and tap **Stop sharing**, or remove FitMesh's access in **Health Connect** settings. Syncing stops right away.
- **Delete data:** ask the organizer. They can delete everything uploaded from your phone.
- The organizer can also pause or remove a phone at any time.

FitMesh isn't a medical device or an emergency service. Missing data doesn't mean anything is wrong with you.

## Health Connect

FitMesh's use of information received from Health Connect follows the [Health Connect Permissions policy](https://support.google.com/googleplay/android-developer/answer/12991134), including its Limited Use requirements.

## Contact

Questions or deletion requests: contact your family organizer, or open an issue at https://github.com/saikrn112/fitmesh.
