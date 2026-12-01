# Architecture

**Status:** Proposed for independent review · **Updated:** 2026-11-30

## Objectives and constraints

Provide a private, dependable read-only family dashboard for Fitbit steps and sleep. Parent and viewer may be in different countries and time zones. Design for multiple independently consenting parents, but demonstrate one real connection first. Health Connect and a custom parent phone app are not necessary for the initial cloud data path; Google's app and internet access are still necessary to get watch data to Google.

```mermaid
flowchart LR
  W[Fitbit Inspire 3] -->|Bluetooth sync| G[Google Health on parent phone]
  G -->|Internet sync| C[Google Health cloud]
  P[Parent browser] -->|Google OAuth consent| O[OAuth callback]
  C -->|read-only API| S[Sync worker]
  O --> T[(Encrypted token store)]
  T --> S
  S --> D[(Health data and sync state)]
  Q[Scheduler / durable jobs] --> S
  S --> A[Alert evaluation]
  A --> N[Notification delivery]
  V[Viewer iPhone Safari] -->|authenticated HTTPS| B[Application API]
  B --> D
  B --> A
```

The diagram is a logical model, not a deployment or a claim that the watch, Bluetooth link, or notification delivery can be monitored directly. The backend fetches only what has reached Google's service. Build a modular monolith and durable worker first; separate interfaces, not a fleet of microservices.

## Proposed stack

TypeScript throughout: responsive React/Next.js application; server-side API and OAuth callback; PostgreSQL for durable records and queue state; a separately runnable worker with a durable PostgreSQL-backed queue. Use a managed Postgres and a managed secret/key service in deployment. This is a proposal, not an implemented or selected hosting provider. Version-pin dependencies during implementation. A fake provider and local development database must enable development without real health accounts or cloud secrets. Validate deployment, backups, and availability before storing real data.

## Trust boundaries and authentication

Separate (1) parent Google consent, (2) viewer authentication and profile authorization, (3) internal service access. The parent connects using OAuth authorization code flow with PKCE, state and a nonce where applicable. Bind single-use state to an authenticated, authorized onboarding session and intended parent profile; validate redirect URI, issuer, audience, identity and callback state. Use Google-approved redirect URLs, no embedded webview. Request only documented activity and sleep read scopes and offline access where applicable. Link the resulting stable provider subject to one parent; guard against linking an unintended account. No token in URLs, local storage, browser logs, client bundles, or source control. Review [Google setup](https://developers.google.com/health/setup) and [authorization guidance](https://developers.google.com/health/migration/data-access) during implementation.

Viewer authentication must use a vetted identity provider with phishing-resistant authentication where available; server sessions are secure, HTTP-only, same-site cookies with CSRF protection, expiry, and revocation. Every endpoint enforces membership and per-parent grants server-side. Parent consent cannot be inferred from the viewer's login. Do not invent production authentication as part of a mockup.

## Data model and contracts

Use stable internal IDs and restrictive foreign keys. Proposed entities:

| Entity | Key fields and invariant |
| --- | --- |
| ParentProfile | id, display name, IANA timezone and effective timezone history; no raw OAuth identity in client responses |
| Viewer / ProfileGrant | identity, parent ID, role, created/revoked timestamps; every read checks an active grant |
| ProviderConnection | parent ID, provider, provider subject, granted scopes, consent state, authorization status, sync settings; unique provider subject per intended owner |
| ProviderCredential | connection ID, encrypted refresh token and key version; separate from health tables; never returned to browser |
| SyncRun / Cursor | connection, data type, attempt/start/end, outcome, safe error code, checkpoint, last successful request; cursor moves only after the entire corresponding batch is durable |
| Steps | provider identity and source record ID or documented aggregation key, interval/date, value and unit, provider update time, fetched time; preserve provider aggregation semantics |
| SleepSession / Stage | provider session ID, start/end instants and offsets, provider processing status, main-session flag when supplied, stage intervals/type, reported summaries and update/fetch timestamps |
| Alert / Delivery | connection, condition, dedupe key, lifecycle, timestamps, channel and delivery state, no sensitive values in external payloads |
| Consent / DeletionRequest | profile, grant, scope and policy versions, timestamps, revocation/deletion state and completion evidence without health payloads |

Use source identifiers and provider versions/update times for idempotent upserts. Store raw provider response only if a reviewed, documented need warrants it; otherwise normalize the minimum fields needed. Preserve unknown stages and unprocessed/incomplete sessions. A provider adapter must specify source data, units, time zone/day boundary, aggregation, revisions and deletion semantics before implementing derived totals.

Proposed API endpoints (all authenticated and scoped): `GET /api/profiles`, `GET /api/profiles/:id/overview?date=YYYY-MM-DD`, `GET /api/profiles/:id/steps?from=&to=`, `GET /api/profiles/:id/sleep?from=&to=`, `GET /api/profiles/:id/connection`, and `GET /api/alerts`. Dates require bounded, validated ranges. Return per-field status and provenance (`observed_at`, `provider_updated_at` if available, `fetched_at`, `as_of`, source); nullable values must not become zero. Responses include only authorized profiles. OAuth begin/callback and revocation endpoints require additional state, CSRF and authorization checks. Final schemas are an implementation deliverable, not a claim the provider supplies each timestamp.

## Sync and lifecycle

1. Parent authorizes; verify the account is linked to Google Health and store credentials encrypted. An authorization success is not proof of available data.
2. Queue a bounded initial backfill. Record the selected range and coverage; paginate until completion. Background jobs and any webhook-triggered jobs use the same idempotent ingestion path.
3. Schedule periodic incremental pulls with a bounded overlap or provider-supported change tracking, subject to verified endpoint behavior. Polling interval and API quota are configurable. Webhooks are optional only after authentication, retry and semantics are verified; periodic reconciliation remains the recovery path.
4. Commit records and checkpoint atomically per unit of work. Use per-connection/type leases with expiry, deduplicated jobs and bounded concurrency; at-least-once execution is expected. Avoid missing late changes via rolling reconciliation and periodic deeper scans. Handle provider-side edits and deletions only using verified API semantics; record unresolved limitations explicitly.
5. Use exponential backoff with jitter for transient errors and honor `Retry-After`; bound retries, send terminal jobs to a dead-letter state, and alert operators without health payloads. Never mark freshness merely because an empty request succeeded.
6. Refresh access tokens server-side; serialize refresh per connection and safely persist rotations. Distinguish invalid/revoked grant from transient errors. On revocation, stop jobs, invalidate credentials, notify the viewer, and follow the parent's chosen deletion policy.

Freshness has distinct clocks: last successful fetch, most recent available step interval, most recent sleep session, and authorization state. No latest event does not prove a disconnected device. Daily rollups, delayed overnight processing and genuinely inactive periods can all delay a value. Thresholds are configurable per metric, applied in the parent's local time, and tested with real data before enabling notifications by default.

## Provider interface and migration

Define an adapter for consent capabilities, account validation, supported data types, paginated fetch, normalization, and provider error mapping. Do not force incompatible sources into false uniformity: expose capability flags, provenance, time semantics, coverage and partial data. First adapter is Google Health; a Health Connect adapter requires a separate Android client and permissions and is explicitly deferred. Apple HealthKit is outside initial scope. Avoid assuming a direct API exposes Bluetooth status.

## Feasibility gates and unresolved decisions

Before production design is considered validated: prove a new Google Cloud project can use the API for the specific account; compare steps and stage records with Google Health; test historical ranges and corrections; check quota and webhook behavior; verify restricted-scope consent, verification and security-assessment requirements for the intended deployment and user count; test refresh token lifetime and reauthorization. Google says legacy Fitbit Web API was turned off November 2, 2026, and its replacement supports Fitbit devices; this does not guarantee any particular scope approval or account eligibility. See [API overview](https://developers.google.com/health/about), [setup](https://developers.google.com/health/setup), [sleep](https://developers.google.com/health/data-types/sleep), and [migration authorization](https://developers.google.com/health/migration/data-access).

If access is not viable, present a decision with evidence: pursue Google verification, or prototype a parent Android Health Connect uploader with explicit permissions, OS background limits, recovery and phone-side operational burden. Do not silently switch architectures. Neither path repairs the watch-to-phone connection automatically.
