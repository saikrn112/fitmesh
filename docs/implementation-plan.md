# FitMesh — Implementation and review plan

**Status:** Proposed · **Updated:** 2026-11-30

## Phase 1: Mom + operator dashboard
1. Feasibility: verify phone/Android version, Fitbit steps and sleep stages in Health Connect, record source IDs, aggregation and historical/background permissions. Today sleep write permission was enabled and data appeared; test persistence.
2. Foundation: create Firebase test project, enable anonymous and Google Auth, provision Firestore/Hosting, implement rules and emulator tests; bootstrap admin UID safely. No custom server.
3. Minimal Android: consent, automatic pending UID registration, status screen, permission requests, WorkManager and Room outbox. No parent login or pairing code. Verify disabled/pending uploads rejected.
4. Dashboard: Google sign-in, pending device approval/label, status, daily steps/sleep and 7/30-day trends, versioned config, pause/revoke and queued sync request. Deploy static web app.
5. Reliability: deterministic writes, source changes/deletions, retry/backfill and stale detection. Test network outage, reboot, background restrictions, revoked permissions and token/device identity recovery.
6. Distribution: Play private testing, opt in with existing Google account, enable auto-updates; test v1→v2 without touching phone if possible. Confirm policy/registration costs and release eligibility.
7. Pilot: actual Mom phone for proposed 7–14 days, compare source data and dashboard, test remote recovery and identify unavoidable local steps. No remote reliance until verified.

## Phase 2 and beyond
Dad: install identical app, consent, grant permissions, approve/name new UID in dashboard; no code changes or new build. Test independent data and permissions; other wearables only if supported by Health Connect. Then exercise plans per person, completion tracking, fitness analytics, reminders and independently hosted family projects. No commercialization, native iOS or always-on backend for MVP.

## Acceptance tests
- Unknown install cannot upload/read health; approved device can write only own permitted records; non-admin cannot approve or modify config; disabled/revoked writes denied including queued offline writes.
- Mom and synthetic second device isolated; same APK enrolls both. Reinstall generates pending identity and cannot overwrite old history.
- Correct daily totals and sleep stage coverage, naps, midnight, timezone changes; no fabricated zero or double counting.
- Offline queue survives restart, duplicate/retry/late correction/deletion converge; bounded backfill, cursor expiry recovery; actual upload acknowledgement distinct from read success.
- Permission removed, Fitbit stops writing, phone offline, worker stopped and Firebase failure produce honest distinct status when observable. Remote request shows pending until acknowledgement; no promise of immediate execution.
- Dashboard works on iPhone Safari; config applies next allowed run; local stop wins; deletion covers local and remote storage as agreed.
- Play update preserves identity, permission state and queued data; report failure or manual intervention honestly. Verify 7–14 day pilot and expected quota use.
- No real health data or credentials in repository/logs; independent rules review, synthetic fixtures, restore test and consent review before launch.

## Review lenses
Android background execution and Health Connect API semantics; Firebase authorization and enrollment abuse; data reconciliation/timezones; privacy/Play policies; minimal UX and remote recovery. Cite exact docs and actual tests; mark untested claims. Decisions still open: hosting region, retention, quotas, exact sync/stale thresholds, phone compatibility, Play eligibility and notification channel. No implementation claimed.
