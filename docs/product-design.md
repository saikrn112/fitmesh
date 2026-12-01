# FitMesh — Product and experience

**Status:** Proposed · **Updated:** 2026-11-30

## Scope
Phase 1 is Mom's phone and one operator dashboard. Fitbit/Google Health already writes steps and sleep into Health Connect after sleep write permission was enabled. This is an observed manual check, not proof of background collection. The goal is unattended collection across countries. Dad and other consenting participants use the identical Android build; no fixed names or device count.

## Setup
Install from a private Google Play testing track and open once. Explain which data is shared, with whom, retention and how to stop. After affirmative consent, automatically authenticate anonymously and register a pending installation. Display a short installation-ID suffix so the operator can match it in person; this is not a pairing code or password. Operator signs into dashboard, verifies the installation and approves/names it. Grant steps, sleep and supported background-read permissions locally. Test sync. No participant login, email entry or daily app interaction; Play Store uses the phone's existing account. No health upload before consent AND approval.

## Participant app
One simple status screen: pending/active/paused, installation suffix, permissions, last successful upload, sync now, recovery instructions and stop sharing. Large controls and plain language. No analytics in MVP. Never hide collection or override local consent.

## Dashboard
Mobile-first static web app usable on iPhone Safari; operator Google sign-in. Device list supports pending approval, labels, revoke, pause, desired sync interval, bounded backfill and request sync. Each device shows app version, permission state, latest heartbeat, last successful read/upload and distinct steps/sleep freshness. Show desired versus applied config. No claim of Bluetooth failure unless directly observed. Display today's steps, latest sleep duration and available stages, 7/30-day histories, sessions/naps, provenance and timestamps. Missing is not zero; sleep stages are estimates. Use participant local timezone and preserve offsets/UTC. Avoid overlapping step sources and distinguish awake time from sleep. Accessible contrast and labels, no color-only statuses.

## Roadmap
- Phase 1: Mom, steps/sleep, status and remote configuration.
- Phase 2: Dad using same install/approval; validate other wearables through Health Connect.
- Phase 3: fitness trends and individual operator-assigned exercise plans, participant view, sets/reps/duration and completion logs; explicit consent and safe limitations. No automatic medical prescriptions, diagnosis or claims of actual adherence from checkmarks.
- Later: reminders, additional metrics with consent, independent family deployments using separate Firebase projects, optional push alerts. No SaaS or multi-family central service in MVP.

## Boundaries
Not emergency monitoring. Missing data does not imply inactivity or illness. Revoke locally or remotely; explain stored-data deletion separately. Android permissions cannot be restored remotely. Play updates and background work are best-effort. Retention, thresholds, notification preferences and actual Android compatibility remain to be confirmed.
