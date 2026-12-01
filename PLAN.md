# Fourislands Aviation Parts Agent System

## Phase 0 · VPS audit and rollout plan

**Status as of 22 November 2026.** The Phase 0 inventory is complete and ready for review. I used `n8n` over SSH for the initial inventory and the existing WHM Terminal session for root checks. The available SSH identity was rejected for direct root login. No service or configuration changes were made.

| Item | Reported in the specification | Verified on the VPS |
| --- | --- | --- |
| OS | AlmaLinux 9 | AlmaLinux 9.9 on x86-64, kernel `5.14.0-687.19.1.el9_8.x86_64`, SELinux disabled |
| Control panel | WHM/cPanel | `11.138.0.28`. The apex domain belongs to `froot`. `n8n.fourislands.net` already belongs to its own cPanel account, `n8n`. |
| Web server | cPanel-managed Apache on 80/443 | Apache `2.4.71 (cPanel)`, configuration syntax OK, with separate vhosts for both domains on 80 and 443. The VPS has a global IPv4 address of `74.208.14.32` and showed no global IPv6 address. Apache listens on IPv4 and IPv6 wildcard addresses. |
| Firewall | CSF or firewalld | `nftables.service` is active and enabled. CSF and LFD service units and the firewalld package were absent. The live input chain has an accept policy and jumps to cPanel Host Access Control, cPanel firewall and cPHulk chains. cPanel rules explicitly allow several service ports, including 2083, 2087 and 3306. The provider firewall configuration remains to be reviewed before any ingress change. |
| Containers | Docker and Podman availability unknown | Podman `5.8.5` and `podman-docker` are installed. Docker CE and its Compose plugin packages were absent, and no Compose provider was found for `n8n`. No running Podman, conmon or rootlessport process was observed. A Podman storage directory exists under the `n8n` account. Inspect its contents before changing container packages. |
| Capacity | 8 vCPU, 16 GB RAM, 320 GB NVMe | 8 CPUs, 15 GiB total RAM with 12 GiB available at audit time, no swap, and 303 GiB available on the filesystem holding `/home` and `/var`. |
| Ports | HTTP, HTTPS and root SSH described | TCP 22, 80, 443, 2083 and 2087 were reachable from the audit client. TCP 3306, 5432 and 5678 were unreachable from that client. The VPS listens locally on 3306 and has no listeners on 5432 or 5678. DNS, mail and RPC also have local wildcard listeners. |
| Reverse proxy | `n8n.fourislands.net` to localhost | `proxy`, `proxy_http`, `proxy_wstunnel`, `headers`, `rewrite` and `ssl` are loaded. No per-vhost userdata include files were found for n8n. These prerequisites support the planned localhost reverse proxy. The live proxy test belongs to Phase 1. |
| DNS and TLS | `n8n.fourislands.net` with AutoSSL | DNS currently returns A `74.208.236.1` and AAAA `2607:f1c0:100f:f000::200`, neither assigned to this VPS. A direct TLS check against the VPS with the n8n hostname failed verification because the vhost presents a self-signed certificate. |

See the [read-only inventory runbook](deploy/aviation-agent/RUNBOOK.md#read-only-vps-inventory) to reproduce these checks.

## Phase 1 infrastructure sequence

1. Record the cPanel account that owns `fourislands.net`, the approved management ingress, and baselines for the main site, Invoice Ninja, SSH and any existing mail or DNS service. Confirm provider console access and save permission-restricted backups of the affected Apache userdata, firewall settings and any Docker configuration. Record the current DNS values and whether Docker or Podman already hosts workloads. Confirm available resources and reserve capacity for the existing applications.
2. The signed Docker RPM preview found a conflict with `podman-docker`, a dependency of cPanel’s `ea-podman`. Preserve those packages. The approved alternative after local testing is Docker Engine `29.10.0` and Compose `5.6.0` in a separate runtime directory with a private socket and dedicated systemd service. Verify the release checksums before installing. Track security fixes and schedule updates manually because the runtime has no RPM update path. Compare host firewall rules, forwarding settings, listeners and existing sites before and after startup. [Docker Engine binaries](https://docs.docker.com/engine/install/binaries/) · [Docker firewall behavior](https://docs.docker.com/engine/network/packet-filtering-firewalls/) · [Loopback publishing](https://docs.docker.com/engine/network/port-publishing/)
3. Create an independent Compose project under `deploy/aviation-agent` with pinned n8n and PostgreSQL 16 images, dedicated named volumes, an isolated bridge, health checks and restart policies. Cap n8n at 4 GB and set `TZ` and `GENERIC_TIMEZONE` to `Europe/Madrid` where applicable. Use `127.0.0.1:5678` for Apache upstream after verifying the port is free. Keep PostgreSQL on the Compose network and use `docker compose exec` for host administration. Generate the database password and `N8N_ENCRYPTION_KEY` into an owner-only, git-ignored `.env` using an example file with placeholders. Validate with `docker compose config --quiet`, then run `docker compose up -d --wait`, check `docker compose ps`, and verify `curl --fail http://127.0.0.1:5678/healthz/readiness`.
4. Reuse the existing `n8n` cPanel account and vhosts. Confirm their document root and check what the current external DNS records serve before scheduling the DNS change. After the DNS change is approved, point the A record at `74.208.14.32` and clear the existing AAAA unless VPS IPv6 is configured and verified. Obtain AutoSSL for the subdomain and preserve HTTP domain validation paths for renewal. Prepare the per-vhost SSL include under `/etc/apache2/conf.d/userdata/ssl/2_4/n8n/n8n.fourislands.net/` and show the exact draft for approval before applying it. Use an HTTP reverse proxy with WebSocket upgrade support, `ProxyRequests Off`, trusted forwarded headers and the verified proxy hop count. Set the editor and webhook base URLs to `https://n8n.fourislands.net/`. Configure HTTPS redirection on the HTTP vhost while preserving validation. Restrict initial editor access to the operator's approved management path before creating the owner account. [cPanel userdata includes](https://docs.cpanel.net/ea4/apache/modify-apache-virtual-hosts-with-include-files/) · [AutoSSL](https://docs.cpanel.net/whm/ssl-tls/manage-autossl/) · [n8n reverse proxy settings](https://docs.n8n.io/hosting/configuration/configuration-examples/webhook-url/)
5. After the include is approved, back up the affected configuration and run `/usr/local/cpanel/scripts/rebuildhttpdconf`, then `httpd -t`. Restart Apache via `/usr/local/cpanel/scripts/restartsrv_httpd` only after explicit confirmation and a successful configuration test. Verify HTTPS, the n8n UI's WebSocket connection and the existing applications. Use `ss -lntup` and Compose port bindings on the VPS, then verify TCP 80/443, SSH, 5678 and 5432 from an authorized external host on each published IP family. Compare against the pre-change baseline. The stack needs no new public ports. Any host-wide change to existing WHM, cPanel, mail or DNS ingress requires separate agreement on how those services will stay reachable. [cPanel firewall requirements](https://docs.cpanel.net/knowledge-base/general-systems-administration/how-to-configure-your-firewall-for-cpanel-services/)
6. Schedule daily backups of a PostgreSQL custom-format dump and the n8n data volume. Use a documented maintenance window if workflow execution and file activity must be paused for consistency. Restrict access, checksum each backup and retain 14 days of successful sets. Keep the encryption key in a separately protected recovery store. Document encrypted off-server copies to a user-selected private object store or backup server. Restore a set into an isolated project with disposable volumes, no public ports and no live workflow egress, then verify PostgreSQL queries, n8n readiness and access to an inert test credential using the recovered key.
7. Schedule monitoring for n8n readiness and an actual PostgreSQL query. Configure failure and recovery comparisons so repeat failures do not flood the operator. Obtain an alert recipient and permission to send a test email through an approved mail relay. Test the alert path with the isolated restore project. Report the HTTPS, external port, backup and restore results for Phase 1 review.

## Risks and decisions

- Docker changes packet filtering and forwarding when it starts. Preserve the live nftables baseline, check Docker's selected firewall backend and IPv6 behavior, and verify published ports from outside. Review the Podman Docker compatibility package and workloads before making package changes.
- The existing DNS, mail, database and control panel listeners mean a host-wide 80/443/SSH-only policy could disrupt services. Review the existing rules and service dependencies before changing public ingress.
- An Apache restart can affect every existing virtual host. The site-specific userdata include, syntax check, saved config and explicit restart approval are part of the change sequence.
- The n8n editor and future webhooks may need different access controls on the same vhost. Phase 1 can restrict the editor immediately. Any public form webhook will need its own authenticated route and verification in Phase 3.
- The Laravel website and Invoice Ninja have deployment procedures in this repository. The agent project will have its own Compose project, data volumes and secrets.
- Later phases need the company's quotation details and terms, margin rules, five emails of each requested source type, the approval channel, and the first tracking carrier. Google Workspace OAuth, OpenAI and Invoice Ninja credentials are provisioned in their respective integration phases. Phase 1 needs the approved editor access path, monitoring recipient and, if off-server backup is configured, the storage destination.

## Phase 1 rollback

1. Pause the agent backup and monitoring schedules, stop the dedicated Compose project with `docker compose stop`, and preserve the database, n8n data volume, deployment configuration and keys.
2. Restore the prior cPanel userdata and DNS values for the affected subdomain. Rebuild Apache's generated configuration and validate with `httpd -t`. Obtain restart confirmation and recheck the original site, Invoice Ninja and management access.
3. Revert the specific firewall rules added for this deployment from the saved baseline, using provider console access if necessary. Compare host listeners and externally allowed ports to the baseline. Disable a newly enabled Docker daemon only after checking for other consumers. Any package removal, firewall flush or volume deletion requires separate confirmation.
4. If recovery requires restoring the agent state, restore the database and n8n data together using the matching encryption key. Verify in the isolated restore project before reactivating the production instance.

Phase 0 inventory is complete. The owner reviewed and approved the plan and authorized Phase 1.

## Phase 1 result

- The VPS runs n8n behind authenticated HTTPS with Let's Encrypt AutoSSL. Requests without the operator credential return 401. The authenticated readiness endpoint returned `{"status":"ok"}`, and the authenticated editor returned its HTML.
- The existing website and `new.fourislands.net` returned HTTP 200 before and after the runtime and Apache changes. The certificate hostname mismatch observed on `finance.fourislands.net` was present in the pre-deployment baseline.
- Ports 5432 and 5678 were unreachable from the external audit client. Local n8n listens on loopback and PostgreSQL uses the Compose network. The existing cPanel and WHM management ports remained reachable.
- A VPS backup and isolated restore passed, including a credential encryption round trip. The daily backup and five-minute health timers are active. Gmail accepted the test alert through authenticated TLS on port 465.
- The user's n8n owner setup and an authenticated editor WebSocket check remain. Container IPv4 forwarding is disabled on the VPS and egress needs verification before Google Workspace or OpenAI integration. PostgreSQL 16 remains in use as specified and the pinned n8n version reports compatibility-only support.

The owner approved Phase 2. The aviation schema, migration runner, and deal
transition tests passed on an isolated PostgreSQL 16.16 database. Phase 3 starts
after the owner reviews the Phase 2 result.

## Phase 3 implementation status

The inactive email and website intake workflow and database migration are
available in `deploy/aviation-agent`. The supplied plain-text marketplace
broadcasts are covered by parser fixtures. The VPS database migrations were
applied after checking a pre-deployment PostgreSQL dump. Gmail Drafts is the
review queue. Aviation Intake was imported into the VPS editor and verified
unpublished. The n8n container reached Gmail and OpenAI over HTTPS. Gmail
OAuth is connected and all seven intake labels exist in the mailbox. The
workflow's PostgreSQL nodes use the dedicated `aviation_intake` role over
the private Compose network. A rollback-only test verified the role can
record a deal and cannot read n8n's workflow table. The replacement OpenAI
credential passed a synthetic classifier test. A separate end-to-end Gmail
test applied Buy-Request and Processed, created deal 2, and queued an
unsent acknowledgment in Gmail Drafts. The normal intake filter was restored.
Website intake passed an unpublished loopback test using dedicated Header Auth.
PostgreSQL recorded the successful test as deal 5 and n8n returned only
`{"accepted":true}`. The existing credentials remain in use for development.
The draft-review notification was delivered to fourislands@fourislands.net
for synthetic deal 6. Its customer acknowledgment remained a Gmail draft. Before
production, rotate the webhook token exposed during a node-only test and
obtain sign-off for shadow rollout. A dashboard is deferred until later.

## Revised architecture for the remaining phases

Laravel 13 will own aviation business logic and the future dashboard. n8n
will handle Gmail and website intake, OpenAI classification, scheduled work,
and draft delivery. PostgreSQL remains the system of record for deals,
approvals, pricing inputs, and audit history. The Python quote prototype
remains a local reference while its behavior is ported to Laravel.

### Phase 4 · Sourcing rollout

The sourcing migrations and unpublished workflows are on the VPS. A synthetic
deal produced one supplier Gmail draft, and a replay produced no duplicate.
The scoped database role also passed overdue-reminder and verified-reply
checks in a rolled-back transaction. Verify scheduled internal reminder
delivery and wire reviewed supplier replies into the workflow before rollout.
Load real suppliers and stock only from verified business data.

### Phase 5 · Laravel quoting and purchase orders

1. Port precise margin calculation and regression fixtures to Laravel.
2. Add an authenticated server-to-server entry point for n8n. Laravel loads
   approved pricing inputs and persists quote versions through the existing
   PostgreSQL functions using a scoped credential.
3. Port the Invoice Ninja adapter. Map verified clients, claim each export,
   record external IDs, and reconcile ambiguous failures before retrying.
   n8n creates Gmail drafts with the verified PDF and sends internal
   approval notices.
4. Add the operator-approved PO path. Match the accepted quote version,
   convert it in Invoice Ninja, record the supplier purchase, and verify
   replay protection.

Acceptance requires quote and revision fixtures, unchanged older versions,
matching currency and totals, a reviewable Gmail draft, and duplicate
prevention across the PostgreSQL and Invoice Ninja boundaries.

The Phase 5 Laravel routes, PostgreSQL functions, and unpublished n8n
workflows are implemented locally. Fixtures cover reviewed supplier replies,
approved client lookup and creation, quote versions, PDF draft preparation,
and verified PO conversion. Invoice Ninja read access was confirmed.
Production still requires approved pricing and currency data, private Laravel
database connectivity, and a live test with an agreed internal client.
The signed EasyApache PHP 8.4 PostgreSQL extension is installed. The
website returned HTTP 200 before and after, and n8n readiness passed.
The website account can reach PostgreSQL over the existing private Docker
bridge. No host listener is published on 5432.
The quote migration script passed checksum verification on the VPS and
committed migrations 006–013 after a verified pre-quote database backup.
n8n remained healthy. PostgreSQL TLS 1.3 was enabled by reload using a
dedicated CA and server certificate. The `aviation_quote` role is staged
with function-only permissions and can use only TLS from the VPS bridge
gateway. The credential was set, login enabled, and the cPanel PHP runtime
connected successfully as the website account with certificate verification.
The VPS-local hostname `aviation-postgres` matches the database certificate.
Laravel deployment and live quote testing are pending.

### Phase 6 · Laravel shipping

Laravel validates the shipping checklist, records tracking and document
metadata, and enforces deal transitions. n8n handles scheduled tracking
checks, internal exception notices, and buyer update drafts. Start with
manual tracking and add the agreed carrier and Google Drive integration
after their credentials and permissions are confirmed.

### Phase 7 · n8n orchestration and Laravel operations

Use an unpublished n8n orchestrator to route triggers to Laravel services and
existing workflows. Verify idempotent event handling, retry boundaries,
dead-letter review, operational SLAs, and the kill switch. Build the Laravel
operator dashboard after the core actions and approval queues are stable.

### Phase 8 · Hardening and staged rollout

Verify backup restore, least-privilege access, credential rotation, logging
and cost controls, prompt regression fixtures, and the operational runbook.
Roll out shadow mode, then draft mode, with sign-off for each step. Keep
external send automation disabled during development and draft rollout.
