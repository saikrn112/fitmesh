# Security, privacy, and operations

**Status:** Proposed · **Updated:** 2026-11-30

## Data protection

- Collect only steps, sleep, and the minimal identity and operational data needed; request read-only scopes. Do not expand to heart rate, location, medication, or other categories without a separate product decision and consent.
- TLS everywhere; managed encrypted storage and encrypted backups. Encrypt refresh tokens with envelope encryption using a managed KMS, per-environment keys and restricted service identities. Define rotation, recovery and incident procedures before production. Never store credentials or personal health records in source code, fixtures, analytics, logs, crash reports, or notifications.
- Enforce profile-level authorization on every request and every background job. Default deny. Separate production and test accounts, credentials, databases, secrets and environments. Use synthetic fixtures by default.
- Consent is explicit, informed, specific and revocable. Provide an accessible mechanism to remove a viewer and revoke the Google authorization. Revocation and data deletion are separate actions: explain what each does. On deletion request, stop jobs, delete credentials and profile data, purge or expire backups on a documented schedule, and retain only minimal non-health audit evidence where justified. Define retention with the family before launch; do not invent a policy as a legal requirement.
- Treat private health information as sensitive regardless of whether a particular health regulation applies. Verify Google's applicable user-data and restricted-scope policies before release. Avoid claiming compliance without assessment.

## Threats and controls

| Threat | Primary controls |
| --- | --- |
| Wrong viewer or parent accesses a profile | Strong authentication, explicit grants, server-side checks, isolation tests, audit events |
| OAuth callback or token theft | PKCE, state binding, exact redirects, secure sessions, encrypted token storage, least privilege, token redaction |
| Lost or changed data | Durable DB, idempotent ingestion, checkpoints after commit, tested backups and recovery |
| Misleading freshness | Separate fetch and data timestamps, explicit unknown states, local time zones, no connection inference |
| Duplicate or missed alerts | Durable dedupe keys, stateful evaluation, retry tracking, quiet hours and alert center |
| Unauthorized operator access | Separate identities, least privilege, access logging, no real data in logs, reviewed access |
| Compromised dependency or CI | Lockfiles, dependency review/scanning, least-privilege CI, isolated secrets, no production data in CI |

## Operating model

Dashboard and alerts distinguish authorization revoked, provider error, no recent data, and unknown. Track job age, failures, last successful fetch, oldest unprocessed job, queue lag, API error rates and notification delivery outcome without including health measurements or identifying parents in telemetry labels. Use opaque IDs and minimize retention of operational metadata. Health endpoints are not appropriate for public unauthenticated monitoring.

Define runbooks for: OAuth reauthorization, Google API outage/rate limits, delayed sync, dead-letter replay, token key rotation, access revocation/deletion, backup restore, and suspected compromise. An incident must identify affected accounts, revoke compromised tokens, rotate keys and notify affected people as appropriate. Backups and restore must be tested; document retention, recovery point and recovery time targets after choosing infrastructure.

## Alert handling

Alert state moves from inactive to pending to active to resolved, with a dedupe key per profile and condition. Distinguish detection, queued notification, provider acceptance, and confirmed delivery where available; never call an accepted message delivered without proof. Failure to deliver keeps an in-app alert visible and retries with a cap. Quiet hours and escalation are configurable in parent time zone; do not bypass quiet hours for presumed emergencies. A dashboard cannot alert anyone if the entire backend is down without an independent external monitor.

## Release checklist

Before handling real data: complete threat review, approve hosting and retention, validate consent and restricted-scope requirements, test tenant isolation, test backup restore and deletion including backups, ensure tokens and logs are redacted, verify rate limiting and incident contacts, and exercise the full authorization/revocation and outage recovery flows. Track unresolved findings rather than implying that this document implements these controls.
