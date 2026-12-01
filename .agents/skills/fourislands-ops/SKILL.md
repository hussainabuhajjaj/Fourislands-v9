---
name: fourislands-ops
description: Implement, verify, or operate Fourislands aviation intake, sourcing, deal workspace, financial documents, and fulfillment in this repository.
---

# Fourislands operations

1. Identify the requested outcome and scope. Read root `CURRENT_TASK.md` for the active checkpoint and `ROADMAP.md` for its phase. Work only on the requested task.
2. Open only the reference that affects the decision. Add another only when the change crosses its boundary.

| Task | Reference |
| --- | --- |
| Laravel, admin UI, schema ownership, or orchestration | [Architecture](references/architecture.md) |
| Intake, sourcing, approvals, deal states, or fulfillment | [Business workflow](references/business-workflow.md) |
| StockMarket.aero, Gmail, OpenAI, n8n, Invoice Ninja, or carriers | [Integrations](references/integrations.md) |
| Pricing, orders, discounts, document versions, or reconciliation | [Financial rules](references/financial-rules.md) |
| Sending, credentials, retries, production, permissions, or rollout | [Safety rules](references/safety-rules.md) |

3. Inspect the relevant routes, implementation, fixtures, and existing evidence before editing. Reuse the existing components and make the smallest complete change. Preserve compatibility and check the existing release state before redoing work.
4. Run targeted tests using the aviation test matrix in `deploy/aviation-agent/README.md`. Distinguish fixture, linked staging, and live evidence.
5. Update `CURRENT_TASK.md` for the active handoff and update affected entries in `ROADMAP.md` and `REQUIREMENTS_TRACEABILITY.md`. Report the result, verification commands and outcomes, and concrete blockers. Stop at the requested boundary. A later phase or production rollout needs its own authorization.
