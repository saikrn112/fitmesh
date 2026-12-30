# FitMesh — Architecture

**Status:** Proposed · **Updated:** 2026-11-30

## Primary path
```mermaid
flowchart LR
  W[Fitbit] --> G[Google Health]
  G --> H[Android Health Connect]
  H --> A[Kotlin collector / WorkManager]
  A --> R[(Room outbox)]
  R --> F[(Firebase Firestore)]
  A <-->|Auth / config / status| F
  F <-->|Firebase SDK| D[Static React dashboard]
  P[Google Play] --> A
```
No continuously running custom API, VPS, queue service or Google Health cloud OAuth integration. Firebase Auth, Firestore, Hosting and Security Rules are the initial managed services. Kotlin, Health Connect SDK, WorkManager, Room; React/TypeScript static dashboard. Use SDK auth and TLS. Google Health cloud API is only a possible future alternative. Separate provider adapters, configuration and analytics; use Firebase Emulator Suite for local development, pin dependencies.

## Enrollment and authorization
Same APK for all devices in this project. On first launch after consent, Firebase anonymous auth yields UID and SDK-managed credentials; UID is installation identity, not physical device identity. Register only minimal pending metadata under own UID. Operator signs in via Google and is authorized by explicit immutable administrator UID allowlist (not just email/domain or any authenticated user). Match visible suffix on phone before approving. No pairing code. Approval document is admin-write-only; unapproved devices cannot upload health or read other installations. Firebase project config is public client config, not an admin secret. No service account key in APK or dashboard. Reinstall/clear data may yield new UID: require approval again, manually map history, never silently merge.

## Firestore contracts (proposed)
- /enrollments/{uid}: minimal pending registration, version and server creation timestamp; own create/read with strict schema, admin list.
- /devices/{uid}: admin-owned approval, label, enabled flag and permitted metrics.
- /devices/{uid}/config/current: admin-owned version, sync interval, allowed metrics, bounded backfill, request ID.
- /devices/{uid}/status/current: device-written heartbeat server timestamp, app version, permissions, read/upload timestamps, per-metric source freshness, applied config version, request acknowledgement and safe error code.
- /devices/{uid}/steps/{dateKey}: deterministic daily aggregate with local date/zone, units, coverage, source provenance, observed/fetched timestamps.
- /devices/{uid}/sleep/{recordKey}: deterministic source-scoped session ID, start/end UTC/offset, stages/unknown values, source and version timestamps.
- /devices/{uid}/labs/{date}: bloodwork, one doc per collection date (lab, source file name, results with value, unit and the report's range). Admin read/write only; imported in the Mac app from a JSON file, never sent to phones.
- Future: /devices/{uid}/plans and completion records, operator writes plans and participant reads own assignments only.

Separate admin-controlled config from device-written status. Explicit default-deny rules for each path and operation; own UID plus approved/enabled and allowed-metric checks on every write. Admin only reads across devices; own config reads remain narrowly scoped. Validate field allowlists, types, ranges and payload size; no wildcard access. Keep raw records only if justified; no sensitive payload in logs. Firestore indexes and bounded queries; paginate. No giant mutable JSON document.

## Sync algorithm
WorkManager unique periodic work, proposed 30 minutes (not exact; minimum supported interval and platform behavior must be verified), network constraints and backoff. First launch schedules worker; reboot recovery and force-stop limitations tested. Every run checks local consent, authentication and approval, downloads config, checks Health Connect availability/permissions including background access and history access where supported, reads bounded changes, caches in Room transaction, uploads deterministic upserts/deletions, and advances durable checkpoints only after persistence/acknowledgement. Handle token expiry, changes-token expiry, late edits, deletions, partial uploads, duplicate jobs and rolling reconciliation. Daily aggregate must use documented Health Connect aggregation/deduplication and verified source filters; compare against Google Health. Preserve sleep sessions and stages, use actual source IDs; missing is not zero. Limit backfill to authorized coverage, handle timezone/travel and daylight saving. Do not upload stale queued records after revoke; discard or quarantine on denied consent. Bound local cache and retry costs.

Record separately last worker run, server-received heartbeat, successful read, acknowledged upload, and newest observed data per metric. A successful empty read does not refresh health freshness. Remote config/request sync is polled on next allowed run, not immediate. Dashboard computes stale status when opened; proactive alerts when closed need optional scheduled serverless logic later. No always-on server in Phase 1.

## Release and portability
Private Play testing track, same signing identity/application ID, increasing version code. Enable auto-update locally; track installed vs released version. Test update from v1 to v2 preserving UID, permissions, queue and data; not guaranteed silent/immediate. Verify Play health declarations, data safety and testing requirements before release. No custom APK updater in MVP. Firebase project per independent family is a future deployment option; parameterize project at build/deploy time, document reproducible setup; common multi-project Play binary not required now. Keep Firebase quotas, region, costs and policies under review; target free tier but no guarantee. No Firebase Functions required initially.

## References to verify during implementation
[Health Connect](https://developer.android.com/health-and-fitness/guides/health-connect), [WorkManager](https://developer.android.com/topic/libraries/architecture/workmanager), [Firebase anonymous auth](https://firebase.google.com/docs/auth/android/anonymous-auth), [Firestore rules](https://firebase.google.com/docs/firestore/security/get-started), [Play testing](https://support.google.com/googleplay/android-developer/answer/9845334). These are design references, not evidence of tested implementation.
