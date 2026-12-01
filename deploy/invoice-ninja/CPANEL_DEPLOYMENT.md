# Invoice Ninja cPanel Deployment Runbook

Target: Invoice Ninja backend `v5.13.54` + React UI `10.11.2026.1` + Four Islands RFQ module and whitelabel customizations.

## Deployable artifact

Upload **only** this archive. It already contains the RFQ backend code, the RFQ UI build, and the compiled assets wired into the Blade entry view:

```text
deploy/invoice-ninja/fourislands-invoiceninja-v5.13.54-rfq.tar.gz
```

```text
b3afc024b54dc1110a343916b59965f41d1f7431daaa5c3c61c2d7f2657bd79e  fourislands-invoiceninja-v5.13.54-rfq.tar.gz
```

The upstream release archive is kept **for provenance/verification only**. Do not deploy it on its own — it has no RFQ code and no custom UI:

```text
deploy/invoice-ninja/invoiceninja-v5.13.54.tar  (not for deployment)
e81d058b1ecbb770349d1b94b672fd45cbf4cab5cef16702fcb8a587130e2aa8
```

Other local files prepared:

- `deploy/invoice-ninja/extracted/` (backend source, git repo, RFQ integrated)
- `deploy/invoice-ninja/ui/` (UI source, built `dist/`)
- `deploy/invoice-ninja/release-staging/` (uncompressed artifact staging, no `.git`)
- `deploy/invoice-ninja/env.cpanel.example`
- `deploy/invoice-ninja/cpanel-preflight.php`
- `deploy/invoice-ninja/deploy-manifest.json`
- `deploy/invoice-ninja/ftp-upload-template.lftp`
- `deploy/invoice-ninja/REMOTE_EXECUTION_CHECKLIST.md`
- `deploy/invoice-ninja/RELEASE_NOTES.md`

## Local verification already completed

- Backend `VERSION.txt` = `5.13.54`; `php artisan --version` = Laravel `12.72.0`.
- Backend git commit `8d433622b` (upstream `v5.13.54` merge + RFQ integration); clean tree.
- UI package version = `10.11.2026.1`; UI git commit `38d70e5c6`; clean tree.
- `npx tsc --noEmit` = 0 errors; `npm run build` succeeded.
- No `react-query` v3 imports remain; all 4 RFQ query/history files use `@tanstack/react-query` v5.
- `php artisan route:list --path=rfq` = 18 routes.
- `laravel/mcp` package discovered; MCP route present.
- Built `dist/index.html` installed as `resources/views/react/index.blade.php`.
- All `/react/*.js|css` references in the Blade view resolve to files in `public/react/`.
- RFQ chunk present in the artifact: `public/react/Rfqs-Dbn6rBab.js`.
- Archive size `256M`; extracted size about `1.2G`.

## Required cPanel Access

Send these details before remote deployment:

- cPanel URL, username, and password, or hosting panel access.
- FTP/SFTP host, username, password, port, and remote path.
- Domain or subdomain for Invoice Ninja, for example `invoices.example.com`.
- Whether cPanel can set the document root to `/path/to/invoiceninja/public`.
- MySQL database name, username, password, host, and port.
- SMTP host, port, username, password, encryption, from address, and from name.
- PHP binary path if known, for example `/usr/local/bin/php` or `/opt/cpanel/ea-php82/root/usr/bin/php`.

## Server Requirements

Invoice Ninja self-hosted currently needs:

- PHP 8.2+.
- Extensions: `bcmath`, `ctype`, `imagick`, `soap`, `gd`, `mbstring`, `openssl`, `tokenizer`, `xml`, `curl`, `zip`, `gmp`, `iconv`, `mysqli`, `intl`; `saxon` is needed for e-invoice validation.
- MySQL 5.7+ or MariaDB 10.3+.
- HTTPS enabled.
- Shared hosting must allow `proc_open`, `exec`, `open_basedir`, and `fpassthru`.

## Preferred cPanel Layout

Use a separate subdomain/app root, not the existing Fourislands app.

```text
/home/USER/invoiceninja/
/home/USER/invoiceninja/public/
```

Set the cPanel document root for the invoice domain/subdomain to:

```text
/home/USER/invoiceninja/public
```

If cPanel cannot point the document root to `public`, use a dedicated folder and an `.htaccess` rewrite only as a fallback.

Do not deploy this into the current Fourislands Laravel application root. It should be isolated under its own subdomain or cPanel application directory.

## Deployment Steps

1. Create the domain/subdomain in cPanel.
2. Create a MySQL database and user, then grant all privileges on that database.
3. Upload `cpanel-preflight.php` to the target app root after extracting a test copy, visit it in the browser, and confirm the verdict is `PASS`.
4. Delete `cpanel-preflight.php` from the server after the check.
5. Upload `fourislands-invoiceninja-v5.13.54-rfq.tar.gz` to the target app root.
6. Verify the SHA-256 on the server matches the value in this runbook:

```bash
sha256sum fourislands-invoiceninja-v5.13.54-rfq.tar.gz
```

7. Extract the archive in cPanel File Manager or terminal:

```bash
tar -xzf fourislands-invoiceninja-v5.13.54-rfq.tar.gz
```

The archive extracts into the current directory. After extraction, `artisan`, `public/`, `storage/`, and `vendor/` must be directly under the app root. Do **not** move a nested directory unless extraction actually created one.

8. Copy `.env.example` to `.env` and apply the values from `env.cpanel.example`.
9. Generate a unique app key if the browser installer does not do it:

```bash
php artisan key:generate --force
```

10. Confirm these folders are writable by PHP:

```text
storage/
bootstrap/cache/
public/logo/
```

11. Run the installer in the browser at the invoice domain, or run the artisan commands below if terminal access is available:

```bash
php artisan optimize:clear
php artisan migrate --force
php artisan db:seed --force
php artisan optimize
```

The migration `2026_11_20_000000_remap_rfq_activity_type_ids.php` remaps stored RFQ activity ids from `141–150` to `171–180` after the upstream `CANCELLED_QUOTE = 170` constant was adopted. It must run with `migrate --force`.

12. Add cPanel cron jobs:

```cron
* * * * * cd /home/USER/invoiceninja && /usr/local/bin/php artisan schedule:run >> /dev/null 2>&1
*/5 * * * * cd /home/USER/invoiceninja && /usr/local/bin/php -d register_argc_argv=On artisan queue:work --stop-when-empty >> /dev/null 2>&1
```

Replace `/home/USER/invoiceninja` and `/usr/local/bin/php` with the actual cPanel paths.

## Stability Checks

After deployment:

- Confirm `https://invoice-domain/setup` or the app login loads over HTTPS.
- Confirm the dashboard loads with no missing JS/CSS (check browser network tab for `/react/*` 404s).
- Confirm `APP_URL` exactly matches the HTTPS domain.
- Confirm `REQUIRE_HTTPS=true`.
- Send a test email from Invoice Ninja.
- Create a test client and draft invoice.
- Generate/download an invoice PDF.
- Confirm `storage/logs/laravel.log` has no fresh fatal errors.
- Confirm cPanel cron ran at least once.
- Confirm queues are not stuck by checking email delivery and scheduled reminder behavior.
- Delete any temporary installer/preflight files from the public web path.

## RFQ-specific verification

- RFQ navigation item is visible and the RFQ list loads.
- Create a draft RFQ; an RFQ number is assigned automatically via `RfqService::save()` / `ApplyNumber`.
- RFQ generated-number setting is available under Settings → Generated Numbers → RFQ.
- Open an existing RFQ and confirm the Comparison, Documents, Activities, History, and Email History tabs load (these are the TanStack Query v5-ported views).
- Generate an RFQ PDF (RFQ hooks in the refactored PDF engine).
- Send an RFQ email and confirm the email record appears in Email History.
- Create a schedule whose related entity type is RFQ and confirm the link opens `/rfqs/:id/edit`.
- `php artisan route:list --path=rfq` reports 18 routes on the server.

## FTP Notes

FTP upload of the extracted app is possible but slow and more failure-prone because the extracted app is about `1.2G` and contains many files. Prefer uploading the single `fourislands-invoiceninja-v5.13.54-rfq.tar.gz` archive once and extracting it through cPanel File Manager or terminal. If the host only allows FTP and no server-side extraction, upload the `release-staging/` contents and verify file counts before running setup.

Use `ftp-upload-template.lftp` only as a template. Keep any credential-filled copy outside the repository.

## Sources Checked

- Official Invoice Ninja self-host install docs.
- Official GitHub release `v5.13.54`.
- Local upstream clone and UI fork history.
