# Aviation Parts Agent Runbook

## Phase 2 database

From the repository root, point `DATABASE_URL` at an empty test PostgreSQL
database using a role with schema creation rights. The runner applies pending
migrations in one transaction and serializes concurrent runs. Keep applied
migrations immutable and add new numbered files for future changes.

```sh
bash deploy/aviation-agent/db/migrate.sh "$DATABASE_URL"
psql -X -v ON_ERROR_STOP=1 "$DATABASE_URL" -f deploy/aviation-agent/db/seed.sql
psql -X -v ON_ERROR_STOP=1 "$DATABASE_URL" -f deploy/aviation-agent/db/test.sql
```

Load the synthetic seed only in test databases. Rerunning it preserves the same
fixture records. The tests roll back their changes.

The deal workflow runs from `new` through sourcing, RFQs, quotations, purchase
order and shipping to delivery. A deal may go to `needs_review` before a
purchase order and reenter at sourcing. Lost, cancelled and delivered are
terminal. Use Gmail's message ID or the originating form request ID as
`source_request_id`. The Gmail thread identifies related messages and can
contain several requested parts. A supplier quote may store a partial extract
while missing values are reviewed.

## Read-only VPS inventory

Run from the repository root using an authorized root SSH account. Confirm the host key through a trusted channel if matching host key material is missing.

```sh
bash -n deploy/aviation-agent/audit-server.sh
ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no \
  root@fourislands.net 'bash -s' < deploy/aviation-agent/audit-server.sh
```

For a configured administrative SSH alias with passwordless sudo, use this command.

```sh
ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no \
  "$FOURISLANDS_SSH_ALIAS" 'sudo -n bash -s' < deploy/aviation-agent/audit-server.sh
```

If direct root SSH is unavailable, use the existing WHM Terminal session. Confirm `id -u` returns `0`. Enter `bash <<'FOURISLANDS_AUDIT'`, paste the contents of `deploy/aviation-agent/audit-server.sh`, then enter `FOURISLANDS_AUDIT` on its own line to run the script in a separate shell.

Review the output for failed commands and summarize findings in `PLAN.md`. Keep raw listener and firewall output in the operator session. The script inventories local listeners and firewall configuration. Any external reachability checks should target the confirmed VPS addresses and the specific ports approved for verification.

For a partial audit using the password-authenticated `n8n` account, run this from the repository root. SSH prompts for the password in the local terminal.

```sh
ssh -T -o StrictHostKeyChecking=yes -o UpdateHostKeys=no \
  n8n@fourislands.net 'bash -s' < deploy/aviation-agent/audit-server.sh
```

## VPS runtime and configuration

Use `/opt/fourislands-aviation` as the root-owned deployment directory. The Docker RPM preview failed because `ea-podman` depends on `podman-docker`, which conflicts with Docker CE. The separate runtime uses official verified Docker Engine `29.10.0` and Compose `5.6.0` binaries and its own systemd service, socket, data directory and CLI configuration. Review upstream security releases when updating these pinned binaries. [Docker Engine binaries](https://docs.docker.com/engine/install/binaries/) · [Compose plugin](https://docs.docker.com/compose/install/linux/)

Capture the VPS firewall, network forwarding settings, listening ports and working website responses before starting the runtime. Confirm the provider console is available. Install the dedicated service from this directory on the VPS.

```sh
cd /opt/fourislands-aviation
bash install-docker-runtime.sh
install -m 0644 systemd/fourislands-docker.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now fourislands-docker.service
bash docker-command.sh info --format '{{.ServerVersion}} {{.CgroupDriver}}'
```

On the first deployment, generate the two secrets directly into the deployment `.env`. Use an existing `.env` on subsequent deployments. Keep the encryption key in a separate recovery store.

```sh
test ! -e .env && (set -C; umask 077; {
  printf 'POSTGRES_PASSWORD=%s\n' "$(openssl rand -hex 32)"
  printf 'N8N_ENCRYPTION_KEY=%s\n' "$(openssl rand -hex 32)"
  printf '%s\n' 'N8N_HOST=n8n.fourislands.net' 'ALERT_EMAIL=fourislands@fourislands.net'
} > .env)
bash docker-command.sh compose config --quiet
bash docker-command.sh compose up -d --wait --wait-timeout 360
bash healthcheck.sh
ss -H -ltn '( sport = :5678 or sport = :5432 )'
```

Expected host output is one listener on `127.0.0.1:5678`. Verify 5678 and 5432 are unreachable from outside the VPS and recheck the existing web and management services against the baseline.

The pinned n8n release reports compatibility-only support for PostgreSQL 16 and recommends 17 or later. The stack and restore test both passed locally on 16.16. A major database upgrade requires its own backup, restore test and rollout.

IPv4 forwarding on this host is disabled. The editor proxy and PostgreSQL work on the host and private network. Verify and scope container egress before Phase 3 begins using Google Workspace and OpenAI.

## Apache, DNS and HTTPS

The main cPanel domain belongs to `froot` and the n8n vhosts belong to the `n8n` account. Install the reviewed [HTTP include](apache/n8n-http.conf) and [HTTPS include](apache/n8n-ssl.conf) only in `std/2_4/n8n/n8n.fourislands.net/` and `ssl/2_4/n8n/n8n.fourislands.net/` below `/etc/apache2/conf.d/userdata/`. Back up the live configuration and existing includes first. The HTTPS include expects a separate Apache operator credential. Create it interactively in a root session before installing the include.

```sh
test ! -e /etc/apache2/conf.d/n8n-editor.htpasswd && (
  umask 077
  htpasswd -Bc /etc/apache2/conf.d/n8n-editor.htpasswd operator
)
chown root:n8n /etc/apache2/conf.d/n8n-editor.htpasswd
chmod 0640 /etc/apache2/conf.d/n8n-editor.htpasswd
/usr/local/cpanel/scripts/rebuildhttpdconf
httpd -t
```

Obtain confirmation for the shared Apache restart after the configuration test. Then run `/usr/local/cpanel/scripts/restartsrv_httpd --graceful`. Correct the subdomain A and AAAA records at the authoritative DNS provider as described in [PLAN.md](../../PLAN.md). Enable AutoSSL only for `n8n.fourislands.net` if it is excluded, then request the certificate for the `n8n` account.

```sh
dig +short n8n.fourislands.net A
dig +short n8n.fourislands.net AAAA
/usr/local/cpanel/bin/uapi --user=n8n SSL remove_autossl_excluded_domains domains=n8n.fourislands.net
/usr/local/cpanel/bin/autossl_check --user=n8n
curl -sS -o /dev/null -w '%{http_code}\n' https://n8n.fourislands.net/
curl -fsS -u operator https://n8n.fourislands.net/healthz/readiness
```

Expect 401 without the Apache password and `{"status":"ok"}` after login. The n8n virtual host runs as the `n8n` account, which needs read access to the password hash. The `operator` password generated during deployment is in `/root/fourislands-n8n-editor-password` with mode `0600`. Open the editor with that credential, complete n8n’s own owner setup, and verify the WebSocket connection from the editor before bringing workflows online.

## Backups, restore and monitoring

Backups stop n8n briefly for a consistent database and data volume snapshot. The timer runs at 03:30 Europe/Madrid. Successful sets remain under `/var/backups/fourislands-aviation` for 14 days. Keep that path root-only and save the original `N8N_ENCRYPTION_KEY` separately. Backups may contain business data and should be encrypted before copying them to a private S3-compatible bucket or a separate backup server with access logging.

```sh
cd /opt/fourislands-aviation
bash backup.sh
backup=$(find /var/backups/fourislands-aviation -maxdepth 1 -type d -name 'backup-*' | LC_ALL=C sort | tail -1)
bash restore-test.sh "$backup"
bash healthcheck.sh
```

The restore test uses separate volumes and a network with no published ports or external routes. It disables live triggers and pending executions in the restored copy. It stops and removes the test containers at the end and prints the project name for inspecting its retained volumes. Use the printed name to identify and review the test volumes before removing them.

Install the monitoring and backup schedules after both checks pass.

```sh
install -m 0644 systemd/fourislands-aviation-{backup,health}.{service,timer} /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now fourislands-aviation-backup.timer fourislands-aviation-health.timer
systemctl list-timers 'fourislands-aviation-*'
journalctl -u fourislands-aviation-health -u fourislands-aviation-backup -n 30
bash -c 'set -a; . ./.env; exec bash healthcheck.sh --test-email'
```

The health timer checks every five minutes and notifies the operator on state changes. Set the `ALERT_SMTP_*` fields in the root-only `.env` for direct delivery through the approved relay. Port 465 uses implicit TLS. Other configured ports require STARTTLS. The first local Exim test for `fourislands@fourislands.net` reached the cPanel mailbox, which is why this deployment uses Gmail SMTP over TLS for the uptime notifications.

## Phase 3 email intake

The inactive workflow is in [intake/workflow.json](intake/workflow.json).
Run the fixture and database tests from the repository root. Use only a
disposable database for the tests.

```sh
node deploy/aviation-agent/intake/test_prepare.js
bash deploy/aviation-agent/db/migrate.sh "$DATABASE_URL"
psql -X -v ON_ERROR_STOP=1 "$DATABASE_URL" -f deploy/aviation-agent/db/test_intake.sql
```

Before enabling the workflow, apply the migrations on the approved VPS
database and check container egress to Google and OpenAI. Complete the n8n
owner setup, then import the workflow and configure these credentials in n8n.

- Enable Gmail API in the Workspace Google Cloud project and create a web OAuth
  client with the redirect URL shown by n8n. Assign the Gmail credential to
  the trigger and Gmail HTTP nodes. Use the Gmail modify scope for reading,
  labeling, and creating drafts. Create the Gmail labels Intake, Buy-Request,
  Supplier-Quote, PO-Order, Shipping, Needs-Review, and Processed.
- Add an OpenAI project API key as an HTTP Header Auth credential on Classify,
  with header name Authorization and value Bearer followed by the key. The
  workflow generator accepts `AVIATION_CLASSIFIER_MODEL` to select a
  structured-outputs-capable Chat Completions model.
- Assign a PostgreSQL credential to the three SQL nodes. Use a dedicated role
  with permissions for the aviation schema and its intake operations.
- Configure Header Auth (for example, X-Aviation-Token) for the website webhook. Have the website server
  POST to `/webhook/aviation-inquiry` with a stable request_id, email, part_number,
  integer quantity, condition, and optional certs_required, language, and aog.
  The public site's browser should submit to its own backend. Scope any Apache
  access change to the exact webhook path so it can accept backend requests.
  To test the unpublished workflow from the VPS, start **Execute workflow from
  Website Intake** on the canvas, then POST to
  `http://127.0.0.1:5678/webhook-test/aviation-inquiry`. Check for HTTP 200,
  the acknowledgment `{"accepted":true}`, and a successful Record Intake
  node. The webhook node's standalone test can echo request headers, so use
  the full workflow for authenticated tests.
- Assign the existing Gmail OAuth credential to Notify Draft Reviewer. It sends
  an internal draft-link notification to fourislands@fourislands.net after
  Queue Approval writes the approval row. Test the link while signed in to
  the connected mailbox. If delivery fails, the approval row and Gmail draft
  remain available for manual review.

Apply Intake only to approved mail for this workflow. Replay a sample email
and a website request twice and verify the persisted deal count. Inspect the
Gmail draft and approval queue without sending the draft. A Gmail event
claims draft creation before contacting Gmail. A failed or ambiguous draft
request needs manual reconciliation in Gmail before resetting
`draft_claimed_at` and replaying the event. Clear Processed before replaying
a failed label or draft run manually. Marketplace notices are stored for
review because the supplied broadcast format identifies posting companies
without a verified reply address. HTML-only email goes to review.

[Google Gmail draft API](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.drafts/create) ·
[OpenAI Structured Outputs](https://developers.openai.com/api/docs/guides/structured-outputs)

## Supplier sourcing development

From the repository root, generate a self-contained VPS migration script:

```sh
bash deploy/aviation-agent/sourcing/stage_vps.sh > /tmp/fourislands-stage-sourcing.sh
bash -n /tmp/fourislands-stage-sourcing.sh
```

Run the generated script as root on the aviation VPS. It verifies a private
database backup before applying both sourcing migrations in one transaction
and prints the two migration versions. n8n can remain running. The script
leaves all n8n workflows unpublished and does not grant database credentials.

Run the migrations on a scratch database and then run
`psql -X -v ON_ERROR_STOP=1 -f db/test_sourcing.sql` from this directory.
The test uses a transaction and rolls back its fixtures.

`aviation.rank_suppliers(deal_id, limit, currency)` uses history for the same
part. It returns condition and certificate matches, the historical quote rate,
and the best comparable price in the selected currency. Missing history yields
no candidates. `aviation.prepare_supplier_rfqs` claims one unsent RFQ per
selected supplier on deals in sourcing. The unpublished workflow in
`sourcing/workflow.json` takes a `deal_id`, creates Gmail drafts, and records
the resulting Gmail draft IDs. Verify MIME locally with
`node sourcing/test_workflow.js` and `node feed/test_workflow.js`.

For a StockMarket.aero request, verify the buyer contact against the listing
before creating or associating a deal. Expand supplier listings and compare
the quantity for the requested condition with the buyer's required quantity.
Verify supplier contacts and register them as supplier records. Pass their
approved IDs as `approved_supplier_ids` with the `deal_id` to create drafts for
that shortlist. An empty list creates no drafts. Omit the list to use
historical ranking. Apply migration 014 before importing this workflow using
`bash deploy/aviation-agent/db/stage_vps_migrations.sh supplier-shortlist`.

For an Invoice Ninja RFQ, set the reviewed vendor ID on the draft RFQ row,
then run `quote/supplier-rfq-workflow.json` with its `rfq_id` after
migration 016. Review and send the resulting draft through Invoice Ninja
or use the Gmail draft as the sending channel. Send once and record the
actual send against the RFQ. If the export result is ambiguous, reconcile
the Invoice Ninja reference `FI-RFQ-{rfq_id}` before retrying.

An ambiguous Gmail failure leaves the RFQ claimed to prevent duplicate drafts.
Search Gmail Drafts for the exact RFQ ID in its subject. If the draft exists,
record its draft ID with `aviation.record_supplier_draft`. If Gmail confirms
there is no draft, clear the claim on that RFQ before retrying. A draft is
still pending review until an operator sends it.

After a supplier draft is sent, record the send time and set the RFQ status to
`sent`. `aviation.due_supplier_follow_ups(delay_days, maximum_follow_ups)`
lists reminder candidates for open deals. Record a completed follow-up with
its listed follow-up number. Replaying the same number has no effect.
The unpublished `sourcing/follow-ups.json` workflow schedules an internal digest
at 09:00 in the workflow timezone. Its initial policy is a three-day delay and
two completed follow-ups per RFQ. Set the timezone and change those parameters
before enabling it if needed. An RFQ stays in the daily digest while it is due,
until someone records the follow-up or the RFQ is closed.

`aviation.record_supplier_reply` accepts `no_bid` or `out_of_stock` for
sent RFQs from the matching supplier address. Verify the RFQ reference and
sender before calling it. Review replies from new addresses before adding
them as supplier contacts.
The unpublished `sourcing/verified-reply.json` workflow accepts the reviewed
`rfq_id`, `gmail_id`, `sender`, and `outcome`. It has no public trigger and is
intended for a caller that has already verified the message and RFQ match.

Load confirmed stock lots into `aviation.owned_stock`.
`aviation.find_owned_stock(part_number)` returns available lots, and
`aviation.find_historical_buyers(part_number)` returns buyers from prior
deals. These functions accept formatted part numbers such as `SOURCE-123`.

## Quote margin development

Laravel is the target for quote calculations. Run the Laravel tests or
calculate from an approved input payload at the repository root:

```sh
vendor/bin/phpunit tests/Feature/AviationQuoteMarginTest.php
php artisan aviation:calculate-margin < approved-quote-input.json
```

The Artisan command reads a JSON object from standard input and writes a
JSON calculation. It makes no database or network calls. The Python service
below is a local reference. Do not deploy the Python reference.

The unpublished `quote/workflow.json` calls Laravel
`POST /api/aviation/quotes` with `deal_id`, `supplier_quote_id`,
`request_key`, `quote_currency`, `currency_places`, and an optional
`exchange_rate_id`. Configure a dedicated n8n Header Auth credential
with a Bearer token for this endpoint. Laravel stores only the SHA-256
hash in `AVIATION_QUOTE_TOKEN_SHA256`. The route returns 404 when the
hash is absent. Regenerate Laravel route/config caches during deployment.

Apply migrations 006–013 and provision the scoped role with
`db/provision_quote_role.sql`. Set the Laravel aviation connection through
`AVIATION_DB_*` over a private route. Verify the connection from Laravel's
runtime before enabling the endpoint. Generate the backup-and-migrate script
with `bash deploy/aviation-agent/db/stage_vps_migrations.sh quote` from the
repository root, then transfer it with a checksum for root execution. Run
`php artisan aviation:check-database`
using the cPanel PHP binary and website account. It verifies the driver,
scoped role, and function privileges without printing credentials or quote
data. The site's EasyApache PHP 8.4 now has `pdo_pgsql`, and its account can
reach PostgreSQL through the private Docker bridge. Configure Laravel with
`AVIATION_DB_HOST=aviation-postgres`,
`AVIATION_DB_SSLMODE=verify-full` and
`AVIATION_DB_SSLROOTCERT=/etc/pki/tls/certs/fourislands-aviation-postgres-ca.crt`.
The VPS-local hostname matches the server certificate. Reverify the hosts
entry and certificate after a container replacement or network change.
The quote role accepts only TLS connections from the host bridge gateway.
Staging caches Laravel's config: after any change to its `.env` (for example a new
Invoice Ninja token), run `sudo -u froot php artisan config:cache` in
`/home/froot/public_html`, or the old value stays in use.
Do not publish a PostgreSQL port.
Use the same request key to retrieve a saved draft even after supplier
quote expiry. Changing the supplier quote, target currency, precision, or
exchange rate requires a new key. An approval or export is a separate action.

Laravel's `QuoteMarginCalculator` is the only price calculator. It takes
decimal amounts as strings, the approved margin-rule records, the quote
currency's precision and, for cross-currency quotes, the approved
exchange-rate record in the requested direction. `margin_rate` is markup on
cost: 0.15 on a cost of 1000 quotes 1150. Migration 006 stores exchange rates and gives quotes references
to their rule and rate. Migration 007 adds explicit rule approval and a
PostgreSQL lookup for eligible quotes.

A quote with an expired validity,
incompatible condition or certificates, excessive MOQ, or insufficient
confidence requires review. Review missing or ambiguous pricing rules as well.
`db/test_quote_margin_inputs.sql` exercises the lookup on a disposable
database and emits a fixture payload for the calculator.

Migration 008 records calculated quote drafts and assigns their version under
a per-deal database lock. Retain the same `request_key` for a retry of the
same calculation. Provide a new key for an intentional revision. A reused
key with different calculated values is rejected. If quote eligibility or
pricing rules change before a retry, review the existing draft before
starting a revision.

The Laravel adapter in `app/Services/Aviation/InvoiceNinjaQuotes.php` creates
a draft for an existing client, downloads its PDF using the returned
invitation key, and builds a Gmail draft payload with the PDF attached.
It checks the returned client, quote number, draft status, and amount.
The line item is priced as a lot so its total matches the stored quote even
when the unit price would need rounding.
Its configured API origin defaults to `https://new.fourislands.net`. Put
an API token from Invoice Ninja **Settings → Account Management →
Integrations → API Tokens** in the Laravel runtime's `AVIATION_INVOICE_NINJA_TOKEN`
secret configuration. After rebuilding the config cache, run
`php artisan aviation:check-invoice-ninja` from the repository root. It
checks the quote listing endpoint and only prints whether access succeeded.
Set an approved buyer and currency mapping in `aviation.invoice_ninja_clients`.
An empty client ID authorizes the export to look up or create the client.
The client check requires an active client, a contact matching the buyer
email, and the explicit Invoice Ninja currency ID in the approved map.
Inherited currency or multiple email matches require manual review.
Verify client tax settings and company quote terms before live export.

An operator records `export_approved_at` and `export_approved_by` on the
intended quote version. Run the unpublished `quote/export-workflow.json`
with that quote ID. The workflow creates the Invoice Ninja draft, checks
its amount, attaches the PDF to a Gmail draft, and records the draft ID in
the approval queue. Gmail sends require a separate review.

Client creation, Invoice Ninja export, Gmail draft creation, and PO conversion
have separate claims. If an external call has an ambiguous result, check
Invoice Ninja or Gmail for the existing reference before clearing any claim.
Use the deterministic quote number `FI-{deal}-V{version}` or client number
`FI-BUYER-{buyer}` to reconcile. Use `quote/supplier-reply-workflow.json`
only after a supplier reply has been matched to a sent RFQ and its sender
verified. The parser recognizes labeled plain-text fields and saves
ambiguous or missing fields for review. Run `quote/purchase-order-workflow.json`
only for a purchase order an operator has matched to the sent quote version
and recorded in `aviation.buyer_purchase_orders`. Conversion records an
invoice ID and one supplier purchase draft, then moves the deal to
`po_received`.

After confirming the supplier's terms, record the approved vendor and
currency IDs, reviewer, and approval time on the row in
`aviation.supplier_purchases`. Apply migration 015 before importing
`quote/supplier-purchase-workflow.json`. Run it with the approved
`supplier_purchase_id`. It creates an Invoice Ninja PO draft at the locked
supplier unit cost and records the returned ID. Review and issue the PO in
Invoice Ninja. If export is ambiguous, search Invoice Ninja for
`FI-SPO-{supplier_purchase_id}` and reconcile that record before retrying.

Run `vendor/bin/phpunit tests/Feature/AviationInvoiceNinjaTest.php` at the
repository root to test with a mocked API.

Bands apply to converted supplier cost before fees. Lower bounds are inclusive
and upper bounds are exclusive. The rule with the most matching qualifiers
wins. A tie requires review. The quote price meets both the gross-margin
percentage and absolute margin floor after rounding up.
