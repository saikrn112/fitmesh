# FitMesh — Security, privacy and operations

**Status:** Proposed · **Updated:** 2026-11-30

Collect only steps, sleep and minimal device diagnostics initially. Participant consent must be explicit, informed, revocable and separate from operator approval. Provide local stop sharing and local permission instructions; remote enable cannot override denial. Explain operator access, retention, cross-border cloud storage and deletion. Do not claim regulatory compliance. Verify Google Play Health Connect/data safety and Firebase policies before handling real data.

## Threats and controls
| Threat | Control |
| --- | --- |
| Anyone installs APK | Anonymous UID is untrusted; pending registration only, no health upload until admin approves verified installation |
| Device impersonation or cross-device access | Firebase Auth SDK, exact UID path checks, admin-only approval/config, default-deny Security Rules |
| Fake admin | Explicit admin UID allowlist managed outside client-writable docs, Google account MFA, no embedded admin keys |
| Pending registration abuse | Minimal bounded schema, no sensitive fields, App Check where supported, monitor quota; App Check is not authorization |
| Lost phone / reinstall | Disable approval immediately, revoke access; new installation requires approval, no implicit identity recovery |
| Data loss / duplication | Room outbox, deterministic IDs, atomic checkpoints, reconciliation, test restore and retention |
| Misleading status | Server heartbeat time separate from local read/upload and metric freshness; unknown upstream status |
| Leakage | TLS, managed encryption, protected local storage, no health data/tokens in source, telemetry, push, screenshots or fixtures |
| Bad update | Play signing, staged test, version compatibility and rollback plan via newer fixed release |

Use separate Firebase test/prod projects; emulator rules tests for unapproved, approved, disabled, other UID, admin and invalid payload. Never permit broad authenticated reads/writes. Do not ship service account secrets. Require verified approval even if App Check succeeds. Limit cached sensitive data, disable inappropriate Android backups, clear local records on stop/revoke as agreed. Firestore offline writes may queue; server rules must reject after revocation. Distinguish pause, revoke and deletion; recursively delete subcollections and expire backups under agreed policy, retaining minimal non-health audit evidence. Verify deletion and backup restoration; document free-tier limitations and export/restore costs.

## Operations
Dashboard surfaces missing permissions, missing heartbeat, stale source data, auth/approval problems, pending uploads, app version and applied config. No claim of exact Bluetooth or watch battery unless verified. Runbooks: permission regrant, upstream Fitbit sync, network/OS restrictions, reinstall and reenroll, revoked device, stale config, quota exhaustion, Play update failure and incident response. Monitor usage against quotas; do not enable paid services without explicit decision. Protect administrator account; revoke affected grants after compromise. No notification with health values by default. Phase 1 status is checked on dashboard open; push/scheduled monitoring is deferred and not guaranteed. Not emergency monitoring.

## Release gate
Test least privilege, consent and deletion, actual background permissions, offline/reboot/force-stop, update persistence, data accuracy, and unattended operation before parents travel. Confirm retention and regions with participants. Use synthetic data until controls pass.
