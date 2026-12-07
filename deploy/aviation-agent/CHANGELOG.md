# Aviation Parts Agent Changelog

## Phase 8 · Agent controls (unreleased)

- Added migration 024 with a single agent control: `paused` (kill switch, the default), `shadow` (read and record only) and `draft` (unsent drafts only), plus the reviewer email for agent notifications. Changes are audited.
- The Aviation Deals panel shows and changes the control. Laravel returns 423 to every agent API call and blocks panel Gmail-draft requests unless the mode is `draft`.
- Intake, supplier RFQ drafts, follow-up reminders and verified supplier replies read the control first. Intake in shadow mode records deals without Gmail labels, drafts or notifications. Notification recipients come from the control instead of a hard-coded address.
- Verified six isolated PostgreSQL suites, 62 Laravel tests, the intake, sourcing and dashboard fixtures, and all eleven workflows in n8n 2.48.7.

## Phase 5 · In development

- Revised the architecture to use Laravel for quoting, fulfillment logic, and the future dashboard while n8n handles automation. Ported quote margin calculation to Laravel with exact decimal arithmetic and verified the existing fixture results.
- Added an authenticated Laravel quote endpoint, scoped PostgreSQL permissions, and an unpublished n8n caller. Verified a saved quote is returned on replay after the supplier quote expires.
- Ported Invoice Ninja draft creation, bounded PDF downloads, and Gmail draft MIME generation to Laravel. Verified the outbound requests and attached bytes with mocked API responses.
- Added separate export claims and remote ID tracking for Invoice Ninja quotes and Gmail drafts. Verified replay protection and isolation between quote revisions.
- Wired the reviewed supplier quote, approved Invoice Ninja export, and verified purchase-order paths in Laravel and unpublished n8n workflows. Tested PDF approval queueing, client lookup and claims, purchase-order replay, and supplier purchase creation.

- Added a FastAPI margin calculator with Decimal arithmetic, specific margin rules, price bands, fees, and stored exchange-rate references. Verified HTTP calculation and validation with fixture rules.
- Added PostgreSQL quote eligibility and approved-rule selection, and an unpublished n8n workflow that feeds stored inputs to the calculator. Verified the stored fixture through the FastAPI endpoint.
- Added versioned quote-draft storage and auditing. Verified that a repeat calculation reuses version 1, a revised calculation creates version 2, and the first version retains its original price.
- Added an Invoice Ninja draft and PDF adapter plus Gmail attachment generation. Verified draft status, total matching, and attachment bytes using a mocked API.

## Phase 4 · Unpublished VPS deployment

- Added historical supplier ranking and idempotent RFQ preparation. Verified ranking, buyer privacy, and replay behavior on an isolated PostgreSQL instance.
- Added draft claim tracking, follow-up eligibility and auditing, no-bid and out-of-stock processing, owned-stock search, and historical buyer lookup. Verified with rollback-only database fixtures.
- Added unpublished n8n workflows for daily internal follow-up reminders and recording reviewed supplier replies.
- Applied the sourcing migrations after a verified VPS database backup. Verified that synthetic deal 8 produced exactly one unsent Gmail draft for RFQ 2 and that a replay skipped Gmail.
- Verified the scoped sourcing role finds overdue RFQs, rejects replies from a nonmatching supplier address, records a matching reply once, and excludes answered RFQs from reminders. The VPS test rolled back all fixture changes.

## Phase 3 · 2026-11-22

- Verified live OpenAI classification and an unpublished Gmail workflow run with a synthetic RFQ. The run applied the expected labels, recorded a deal, and queued an unsent Gmail draft.
- Verified authenticated website intake over the VPS loopback interface. The website branch now acknowledges successful storage with a minimal JSON response.

- Added an inactive n8n workflow for Gmail and authenticated website intake, transactional deduplication, review routing, draft acknowledgements, and approval records.
- Added a parser and fixtures based on the supplied marketplace broadcasts. Live activation requires n8n credentials, a notification destination, and an outbound connectivity check.

## Phase 2 · 2026-11-22

- Added the aviation schema, SQL migration runner, and database-enforced deal transitions.
- Verified the migrations and seed can be rerun on PostgreSQL 16.16. Tested all 121 status pairs and verified that direct SQL rejects skipped stages, invalid initial states, and duplicate requests.

## Phase 1 · 2026-11-22

- Added the loopback-only n8n deployment with an internal PostgreSQL 16 service, health checks and log rotation.
- Verified the scoped Apache candidate against the VPS configuration without reloading the live service.
- Added a private Docker runtime because the Docker Engine RPM conflicts with cPanel's Podman packages.
- Added consistent backups with 14-day retention, an isolated restore test, and daily backup and uptime monitoring timers.
- Passed the local Compose startup, backup and isolated restore checks on PostgreSQL 16.16, including an inert credential round trip. n8n reports compatibility-only support for PostgreSQL 16.
- Installed the separate Docker runtime on the VPS and passed the backup and isolated restore there. IONOS published the n8n address and AutoSSL issued a certificate for that hostname.
- Fixed the n8n vhost's inherited 401 error handling and gave its cPanel account read access to the operator password hash. Verified three anonymous paths return 401 and authenticated editor and readiness requests succeed.
- Enabled the backup and health timers. Verified Gmail accepted the test alert over TLS on port 465.

## Phase 0 · 2026-11-22

- Added the VPS inventory script and runbook.
- Documented the infrastructure sequence, verification steps and rollback in `PLAN.md`.
- Recorded VPS findings from the unprivileged SSH inventory and identified the remaining administrative checks.
- Completed the administrative checks through WHM Terminal and verified selected ports from outside the VPS.
