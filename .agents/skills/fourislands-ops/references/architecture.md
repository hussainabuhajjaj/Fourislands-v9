# Architecture

- The existing custom Laravel admin is the Deal Workspace. Keep its Blade layouts, admin guard, and permissions. Never migrate to Filament. The workspace covers customers, suppliers, deals, email, documents, quote versions, POs, margins, discounts, approvals, and shipping.
- Fourislands Laravel owns business rules and is the business source of truth. The aviation PostgreSQL schema stores deal state and audit history, with SQL functions enforcing transitions and concurrent claims. n8n owns event routing, scheduling, and connector calls. Agents exchange state through deal records under a master orchestrator.
- Keep business state out of n8n execution data. Invoice Ninja owns financial document records and their external IDs. Laravel owns their linkage to the deal and its approvals.
- The master prompt proposed a Python/FastAPI pricing service. The accepted Laravel redesign moved production arithmetic to Laravel. The Python code under `deploy/aviation-agent/quote` is a local reference.
- Start in `routes/panel.php`, `routes/api.php`, `app/Http/Controllers/Panel/AviationDeal*`, `resources/views/panel/aviation-deals`, and `app/Services/Aviation` as relevant. Plain SQL migrations, role provisioning, and fixtures are under `deploy/aviation-agent/db`. The test matrix and topology live in `deploy/aviation-agent/README.md` and `RUNBOOK.md`.
