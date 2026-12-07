# Fourislands handoff for Claude

## Start here

Work from this repository. Read `AGENTS.md`, then invoke the local
`fourislands-ops` skill at `.agents/skills/fourislands-ops/SKILL.md`. Read
`CURRENT_TASK.md` and only the reference files needed for the task at hand.

## Project facts

- The custom Laravel admin is the business source of truth. Do not migrate it
  to Filament.
- Invoice Ninja is the financial-document system. Gmail is communication. n8n
  orchestrates and must not own business state. OpenAI may classify, extract,
  and draft, but must not calculate pricing or margins.
- All currently available Fourislands resources are **staging**. There is no
  production environment in scope. Some configuration values and prior notes
  use the word `production`; treat that as a label to correct before an
  integration run, not as lifecycle evidence.
- Outgoing messages stay as drafts. Do not send mail, place supplier orders,
  take payments, or create financial commitments without separate approval.
- Never expose credentials, tokens, or secret values.

## Current checkpoint

The completed local milestone enforced shipping documents and approvals and
made the Deal Workspace timeline visible. Local evidence is recorded in
`CURRENT_TASK.md`.

The next milestone is one genuine synthetic deal through the existing staging
Laravel, aviation PostgreSQL, and n8n services. Migration 023 is present in
the working tree but must not be applied until the exact target database,
migration ledger, backup and restore capability, deployment state, and
test-only integration identities are verified.

## Read-only discovery findings

Reusable staging components:

| Component | Location | Verified state |
| --- | --- | --- |
| Laravel | remote staging release at `/home/froot/public_html` | configured with an aviation PostgreSQL connection |
| Aviation PostgreSQL | service `aviation-postgres`, DB `n8n`, PostgreSQL 16.16, TLS | reachable by the scoped `aviation_quote` application role |
| n8n | existing staging stack, loopback port 5678, documented root `/opt/fourislands-aviation` | must be health-checked and its workflow/credential scope verified |
| Local Docker | this repository | stopped local Laravel/MySQL and fixture or restore volumes, suitable for regression only |

Important gaps:

1. The deployed Laravel release did not contain Migration 023 UI/release code.
2. The application database role cannot read the migration ledger. Use a
   migration-admin read-only query to determine whether
   `023_shipping_readiness.sql` is actually pending.
3. The Laravel environment label was `production` even though the operator
   declares the environment staging. Correct it only as an approved staging
   configuration change.
4. Existing Invoice Ninja, Gmail webhook, and API-auth configuration were
   detected as present without printing values. Their test identity and scope
   remain unverified. OpenAI, Google Drive, and StockMarket permissions also
   remain unverified.
5. Local PostgreSQL 15 has no aviation schema. Do not build a second staging
   environment unless the existing remote staging stack cannot satisfy the
   preflight.

## Safest next action

Run a read-only staging preflight. Confirm the remote release, n8n readiness,
PostgreSQL migration ledger, backup location plus a recent restorable backup,
and the non-secret identifiers for the Gmail test mailbox, OpenAI project,
Invoice Ninja test company, and optional Drive folder and StockMarket access.
Then stop for approval before deployment, migration, workflow activation, or
any external integration exercise.

## Minimal prompt for Claude

```text
Use the repository's fourislands-ops skill. Treat every available Fourislands
resource as staging. Resume from CURRENT_TASK.md and perform only the next
read-only integration-staging preflight. Do not alter files, infrastructure,
databases, workflows, or external services. Do not expose secrets or send
emails. Report evidence, missing identifiers, and the exact approval boundary.
```

## Operating constraints

Use synthetic records and controlled integrations. Preserve versions, audit
history, idempotency, retries, approvals, permissions, and the kill switch.
Never fabricate aviation availability, certificates, traceability, prices, or
shipping evidence. Keep Deal 1 and Deal 2 unchanged except in explicitly
isolated test work.
