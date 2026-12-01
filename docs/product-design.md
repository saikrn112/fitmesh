# Product and experience design

**Status:** Proposed for review · **Updated:** 2026-11-30

## Purpose and boundaries

Help an adult family member in the USA see the numbers a consenting parent in India chooses to share: daily steps and sleep duration and stages. Make the age and origin of data visible. Fitbit Inspire 3 is the first target; phone model, Android version, and account details remain to be verified. Support separate parents and permission grants from the outset.

Do not generate scores, diagnoses, semantic interpretations, adherence judgments, or automated advice. Device-reported sleep stages are estimates. No steps record is not proof of zero steps; no sleep record is not proof the person did not sleep. Not an emergency monitoring system.

## Roles and consent

- **Parent:** owner of their Google Health data; explicitly grants specific scopes, can revoke access and request deletion independently. No parent shares another parent's data.
- **Family viewer:** invited and authenticated person with access only to explicitly shared profiles. The initial deployment may have one viewer, but do not use a shared Google account or password.
- **Operator:** maintains infrastructure; administrative access is separate from health viewing. Operational logs must not expose health values or tokens.

Onboarding explains exactly which categories are collected, who can view them, retention, revocation, and how to get help. Parent signs in directly with Google using the system browser; never collect a Google password. Inform parent that revocation can stop future access and how to request deletion of already-stored data.

## Core screens

1. **Family overview:** one card per authorized parent, showing today's step count and local date, latest sleep duration and stage totals if available, last data timestamp, and an honest status. The displayed values are examples only in mockups and must never be shipped as real data.
2. **Parent detail:** daily step totals with a 7-day/30-day numeric history; sleep sessions with start/end, total sleep, awake/light/deep/REM durations and a timeline if the provider supplies them. Support naps and multiple sessions. Tap a date to inspect values and source/update timestamps. Clearly flag unavailable, pending processing, partial, or stale data.
3. **Connection details:** authorization status, last successful provider request, last available steps and sleep records, last successful application refresh, and any actionable recovery instructions. Show Bluetooth as unknown unless independently observed and sufficiently fresh.
4. **Sharing and settings:** parent access and revoke/delete instructions, viewer access management, display time zones, configurable alerts and quiet hours, and account sign-out.

Prefer a responsive mobile-first web app accessible in iPhone Safari; installing to the home screen is optional. Test current iOS notification support and installation/permission prerequisites before promising push. A persistent in-app alert center is required even if push delivery is unavailable. No remote notification should contain health values or medication names by default.

## Data presentation rules

- Default to the parent's IANA time zone, initially Asia/Kolkata if confirmed; show the date, zone, and units. Preserve UTC instant and original offset. Do not silently assign historical data to a new zone when a parent travels; timezone history and provider date semantics need validation.
- Render daily steps from the provider's documented aggregation, without summing overlapping sources. Missing is a dash with an explanation; actual zero is shown only when the provider supplies a reliable zero.
- Show all recorded sleep sessions; summarize a main sleep session only when the provider identifies one. Keep awake duration separate from time asleep; compute stage totals only from valid, non-overlapping segments and distinguish incomplete/unknown from zero. Do not assert that sleep stages add up to session duration.
- Provide explicit loading, empty, partial, stale, authorization-required, provider-error, and offline views. A successful API request with no new records is not new health data.
- Accessibility: responsive layout, text scaling, readable contrast, keyboard and screen-reader labels, not color alone for status; parent-facing setup uses large controls and plain language.

## Alerts and future scope

The first release supports configurable alerts for failed authorization, sustained provider errors, and absent new data, with separate activity/sleep rules, deduplication, recovery notifications and local quiet hours. Delivery must be opt-in, status must remain visible in-app, and no delivery should be described as guaranteed.

Medication and water reminders, parent acknowledgement, native Android apps, direct Bluetooth detection, and Samsung integration are future work, not committed first-release behavior. If built later, a reminder acknowledgement only means “marked done”; it cannot prove ingestion. No monitoring should be marketed as medical care or emergency response.

## Questions for review

Which parent phone and Android version? Are Fitbit and Google Health accounts already migrated and synced? Which viewer identities and notification channels are preferred? What retention and alert thresholds do the parents accept? What should happen to previously shared data if a parent stops sharing? These choices are product decisions, not assumptions to encode silently.
