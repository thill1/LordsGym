# Daily backup (GitHub Actions + Supabase + Cloudflare R2)

Automated end-of-day backup. **GitHub Actions** connects to the **production Supabase database** (project `ktzvzossoyyfvexkgagm`, `https://ktzvzossoyyfvexkgagm.supabase.co`) with `pg_dump`, verifies the dump, and uploads it to a **private Cloudflare R2 bucket** (`lords-gym-backups`).

> Production is `ktzvzossoyyfvexkgagm` (the host returned by https://lordsgymoutreach.com/api/public-supabase-config). Older docs mention `mrptukahxloqpdqiaxkb`; that is the pre-cutover project and is gone. Do not use its keys or URLs.

## What runs

Daily at **07:00 UTC** (11 PM PST / midnight PDT), or on demand via **Actions → Daily backup (Supabase → R2) → Run workflow**.

| Step | Result |
|------|--------|
| Require secrets | Fails with one `::error::` line per missing secret |
| Migrations export | `backup/schema-YYYYMMDD.sql`: concatenated `supabase/migrations/` (reference copy, no DB access) |
| PostgreSQL client | Installs a `pg_dump` matching the server major version if the runner's is older |
| `scripts/backup-db.sh` | Dumps the live database, verifies it, writes checksums (see below) |
| Upload | `aws s3 cp` to R2, then checks every file's size with `head-object` |

Any failure fails the job (GitHub emails the repo owner); there are no `continue-on-error` steps, so a red run means **no trustworthy backup for that day**.

### Files per day (in R2)

```
backups/2026-12-05/
  schema-20261205.sql                  migrations concatenated (reference)
  db/
    db-full-2026-12-05.dump            pg_dump custom format: schema + data for public, auth, storage
    schema-live-2026-12-05.sql.gz      schema of the LIVE database (same schemas), plain SQL
    data-public-2026-12-05.sql.gz      data of the public schema, plain SQL
    rowcounts-2026-12-05.tsv           row count per public table (+ auth.users) at backup time
    manifest-2026-12-05.json           project ref, pg versions, file sizes (no secrets)
    SHA256SUMS                         checksums of the files above
```

Included schemas: **public** (site data: products, calendar, content, settings…), **auth** (users, identities, password hashes), **storage** (bucket and object *metadata*). 

**Not included:** the files inside Supabase Storage buckets (the `media` images/uploads themselves), Edge Function code and secrets, database roles, project settings and API keys. Edge Functions live in `supabase/functions/`; storage files would need a separate copy job.

The dump contains customer data and password hashes. It goes only to the private R2 bucket. Never attach it as a GitHub artifact.

### Built-in checks (`scripts/backup-db.sh`)

- `SUPABASE_DB_URL` must be a **Session pooler** string (port 5432), for user `postgres.ktzvzossoyyfvexkgagm`. The script rejects the direct `db.<ref>.supabase.co` host (IPv6-only, unreachable from GitHub runners), port 6543 (transaction pooler, unsupported by `pg_dump`), and any other project.
- Each file must be non-trivial, gzip files must pass `gzip -t`, and `pg_restore --list` must read the dump.
- The dump must contain `auth.users` and data for every non-empty public table.
- `sha256sum -c` passes before upload; after upload each object's size is compared with the local file.

## GitHub secrets (Settings → Secrets and variables → Actions)

| Secret | What it is | Where to get it |
|--------|------------|-----------------|
| `SUPABASE_DB_URL` | Postgres **Session pooler** connection URI for the production project | [Supabase dashboard](https://supabase.com/dashboard/project/ktzvzossoyyfvexkgagm) → **Connect** (top bar) → **Connection string** → Method **Session pooler** → copy the URI (`postgresql://postgres.ktzvzossoyyfvexkgagm:[YOUR-PASSWORD]@aws-1-us-west-1.pooler.supabase.com:5432/postgres`). Replace `[YOUR-PASSWORD]` with the database password (URL-encode special characters). |
| `CLOUDFLARE_ACCOUNT_ID` | Cloudflare account ID | `31b249266502ceaf30dbbbfcb5f601e0` (account that owns the Pages project and the bucket) |
| `R2_BACKUP_BUCKET` | R2 bucket name | `lords-gym-backups` |
| `R2_ACCESS_KEY_ID` | R2 API token Access Key ID | R2 API token `github-backup-daily` (Object Read & Write on `lords-gym-backups` only) |
| `R2_SECRET_ACCESS_KEY` | R2 API token Secret Access Key | Same token (shown once at creation) |

The database password is under [Project Settings → Database](https://supabase.com/dashboard/project/ktzvzossoyyfvexkgagm/database/settings). Only reset it if nobody knows it; a reset also breaks anything else that connects with it.

**No longer needed by this workflow:** `SUPABASE_SERVICE_ROLE_KEY` and `VITE_SUPABASE_URL` (the old calendar export used them). The backup no longer touches the Supabase API keys, so key rotation does not affect it. `VITE_SUPABASE_URL` is still used by the site build. Delete the old `SUPABASE_SERVICE_ROLE_KEY` secret from GitHub if it exists.

Hardening idea: create a dedicated read-only Postgres role for backups instead of using the `postgres` password.

## Retention

The bucket has a lifecycle rule that expires objects under `backups/` after **90 days**. Change it under **R2 → lords-gym-backups → Settings → Lifecycle rules**. Scheduled workflows in a public repo are disabled by GitHub after 60 days without repository activity; if the daily job ever stops appearing, re-enable it under the Actions tab.

## Restore

1. Download `db-full-<date>.dump` and `SHA256SUMS` from R2 and check `sha256sum -c SHA256SUMS`.
2. Restore into a **new or scratch** project first (never straight over production):
   ```bash
   pg_restore --no-owner --clean --if-exists -d "$TARGET_DB_URL" db-full-<date>.dump
   ```
   `schema "public" already exists` is harmless on Supabase projects. For a partial restore use `pg_restore --list` and `-t <table>`, or `-n public`.
3. `schema-live-<date>.sql.gz` and `data-public-<date>.sql.gz` are readable fallbacks.
4. Storage files, Edge Functions and secrets must be restored separately.

More background: [BACKUP_RESTORE.md](BACKUP_RESTORE.md), [SUPABASE_BACKUP_DATABASE.md](SUPABASE_BACKUP_DATABASE.md).

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| `Missing GitHub Actions secret: …` | Add the named secret (table above). |
| `Cannot connect with SUPABASE_DB_URL` | Wrong/changed database password, string not from the Session pooler, or project paused. Copy a fresh string from **Connect**. |
| `uses the direct connection` / `port 6543` | Use the **Session pooler** string (host `*.pooler.supabase.com`, port 5432). |
| `user is 'postgres.…', expected 'postgres.ktzvzossoyyfvexkgagm'` | The string belongs to a different project. |
| `Upload verification failed` | Check the R2 token still has Object Read & Write on `lords-gym-backups` and the account ID matches. |
| `403` / `Access Denied` on upload | Same: token scope, or token revoked. |
