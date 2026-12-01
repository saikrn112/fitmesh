# Implementation and independent review plan

**Status:** Draft for review · **Updated:** 2026-11-30

## Milestones

1. **Feasibility spike:** establish project and consent in a non-production environment, connect one consenting Fitbit/Google Health account, query steps and sleep, compare results with the source, and record field availability and time semantics. Verify access, Google review requirements and token behavior; no commitment to unattended production until proven.
2. **Foundation:** choose hosting, identity and retention; create private repository and CI; implement schema, migrations, secrets handling, fake provider and tenant-aware authorization. Produce a minimal local development path without real credentials.
3. **Ingestion:** implement OAuth and a provider adapter, durable sync, idempotence, backfill, checkpointing, retries, reconciliation and monitoring. Validate with synthetic and consented test data.
4. **Dashboard:** implement responsive accessible family overview, history, sleep details and connection diagnostics with all empty, stale and error states. Establish time zone and aggregation behavior against actual provider responses.
5. **Alerts and operations:** implement configurable conditions, durable dedupe, quiet hours, in-app alert center, a tested delivery channel, and runbooks. Verify whether iOS web push prerequisites are acceptable before depending on it.
6. **Family pilot:** verify parent consent, viewer isolation, real watch sync, long-running authorization and recoveries before any remote reliance. Record actual limitations. Samsung/Health Connect, Android companion, medication and hydration are separate follow-on proposals.

## Acceptance scenarios

- One parent grants and another denies consent; denied data cannot appear. A viewer without a grant cannot retrieve another parent's data by modifying a URL or ID.
- Fitbit data arrives after an offline period; the last-known record remains labeled stale, then updates once fetched. A successful empty fetch advances request status, not the latest health-data timestamp.
- Fitbit stops syncing but API requests still succeed: the UI shows no recent data and does not claim a Bluetooth failure. An API outage, expired token, and no new records each produce distinct states.
- An incomplete or stage-free night shows available values and missing stage values without invented zeroes. Two sleep sessions and a sleep session across midnight display correctly. Daily totals avoid overlapping-source double counts.
- Retry, duplicate jobs, a crash before and after checkpoint, provider revision, backfill overlap, rate limit, and a late record do not silently lose or duplicate data. Provider deletion behavior is tested when supported and otherwise documented.
- Revocation stops future retrieval. Deletion removes data according to the approved policy, including backup lifecycle, and isolates the other parent. Logs and push payloads contain no tokens or health values.
- Verify date boundaries and quiet hours in India and the viewer's time zone, including daylight-saving changes where applicable. Test iPhone Safari, text scaling, screen-reader labels, offline display, push eligibility and denial.
- Independently test backup restore, worker restart, unavailable notification service, expired test authorization, and reauthorization. Use realistic fault injection and a documented operational runbook.

## Review assignments

The user may ask separate agents to review independently; the following are suggested review lenses, not completed reviews:

1. **API and feasibility:** verify Google Health endpoint semantics, data coverage, quotas, scopes, test-user/token lifetime, verification, and realistic fallback. Cite current primary documentation and flag untested claims.
2. **Security and privacy:** challenge OAuth and identity binding, cross-profile authorization, token/key handling, consent, revocation, deletion, backups and sensitive telemetry.
3. **Reliability and data:** challenge time zone/date rules, provider aggregation, missing versus zero, updates/deletions, backfill, cursor atomicity, retry and operational alerting.
4. **Product and accessibility:** assess clarity for a remote parent and iPhone viewer, honest connection state, onboarding/recovery, accessibility, alert fatigue, and the no-semantic-analysis requirement.

Each reviewer should cite exact document locations, rank material issues, distinguish facts from assumptions, and propose concrete corrections. Resolve blocking findings before implementation.
