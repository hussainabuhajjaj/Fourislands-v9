# Release notes — Four Islands Invoice Ninja

Prepared: 2026-11-20. Local artifacts only. **Nothing has been deployed.**

## Components

| Component | Previous | Current |
| --- | --- | --- |
| Backend | `v5.13.26` | `v5.13.54` |
| Backend Laravel | `12.62.0` | `12.72.0` |
| React UI | `25.06.2026.1` | `10.11.2026.1` |
| Data layer | `react-query` v3 | `@tanstack/react-query` v5 |
| RFQ module | custom | custom, integrated |

## Source commits

- Backend repo: `deploy/invoice-ninja/extracted/`
  - `8d6f4ea48` — Four Islands RFQ module + PDF/whitelabel integrations (base v5.13.26), tagged `fourislands-rfq-5.13.26`
  - `1dde0a1d2` — Merge tag `v5.13.54`
  - `8d433622b` — Fix RFQ integration after v5.13.54 upgrade
- UI repo: `deploy/invoice-ninja/ui/`
  - `550b0de` — Four Islands RFQ module + whitelabel customizations (base 25.06.2026.1), preserved on `fourislands/rfq-25.06` and backup branch `fourislands-rfq-ui-backup-25.06`
  - `500192411` — upstream `origin/main` = 10.11.2026.1
  - `1de84faaa` — cherry-picked RFQ/whitelabel delta onto 10.11.2026.1
  - `38d70e5c6` — TanStack Query v5 port + RFQ route/type fixes

## Upstream changes pulled in

28 releases / 921 commits / 2,165 files (675 added, 88 deleted, 1,377 modified), including 12 migrations and fixes across ~574 test files. Notable items adopted:

- MCP route and `laravel/mcp` package.
- `league/openapi-psr7-validator`, `nikic/php-parser` dependencies.
- Refactored PDF engine (`GeneratesCounter`, `VendorHtmlEngine`) with RFQ hook points preserved.
- Webhook translation map, email-history validation, protected-download signature middleware.
- Breaking changes checked: `charts/project_analytics/{project}`, `showBlob/{entity_type}/{invitation_key}`, `minimum_client_version` `5.0.203`.

## RFQ integration changes

- Activity constants moved to `171–180` because upstream owns `CANCELLED_QUOTE = 170`; migration `2026_11_20_000000_remap_rfq_activity_type_ids.php` remaps stored ids `141–150`.
- New `app/Services/Rfq/ApplyNumber.php`, wired via `GeneratesCounter`, `RfqService::save()`, `RfqRepository::save()`, `getNextRfqNumber()`.
- RFQ webhook events, email-history entity resolution, PDF/email null-safe branches.
- 18 RFQ API routes.
- 25 RFQ UI source files under `src/pages/rfqs/`, ported to TanStack Query v5.
- UI fixes: `rfqRoutes` import, RFQ-aware email `Contact` typing, RFQ generated-numbers route, RFQ schedule related-entity type/route.

## Verification performed

- `php -l` clean on changed PHP files; `composer install` and `composer validate` (only SPDX license warning).
- `php artisan package:discover` OK including `laravel/mcp`; `route:list --path=rfq` = 18; `route:list --path=mcp` OK.
- `npx tsc --noEmit` = 0 errors; `npm run build` succeeded.
- Staged release checked: Blade asset references all resolve, RFQ chunk present, no `.git` included, 18 RFQ routes from staged tree.

## Artifacts

- Deployable: `fourislands-invoiceninja-v5.13.54-rfq.tar.gz` — 256M
  - SHA-256 `b3afc024b54dc1110a343916b59965f41d1f7431daaa5c3c61c2d7f2657bd79e`
- Upstream reference only: `invoiceninja-v5.13.54.tar` — 235M
  - SHA-256 `e81d058b1ecbb770349d1b94b672fd45cbf4cab5cef16702fcb8a587130e2aa8`
- Uncompressed staging: `release-staging/` — about 1.2G

## Deployment status

Not deployed. Awaiting explicit confirmation and cPanel/FTP credentials. See `CPANEL_DEPLOYMENT.md` and `REMOTE_EXECUTION_CHECKLIST.md`.
