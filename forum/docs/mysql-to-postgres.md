# Runbook: forum MySQL → Postgres

Moves the `/forum/` app's data from the Cloud SQL **MySQL** instance `prod`
(database `forum`) to the Cloud SQL **Postgres 18** instance `sre-bible`
(database `forum`), so `prod` can be retired. Mirrors password-exchange's
migration (`password-exchange/docs/runbooks/mysql-to-postgres.md`).

| file | what it does |
|---|---|
| `forum/scripts/mysql-to-postgres.sh` | stages `preflight`, `bootstrap`, `schema`, `load`, `verify`, `reset`; rehearsal and cutover run the same script |
| `forum/sql/postgres-schema.sql` | Postgres DDL (owner `forum_owner`, grants for `forum_app`) |
| `deploy/terraform/` | database `forum`, proxy GSA `mysite-sql`, `roles/cloudsql.client`, Workload Identity for KSA `default/mysite` |
| `k8s/mysite.serviceaccount.yaml`, `k8s/mysite.yaml` | KSA `mysite`, cloud-sql-proxy native sidecar, Secret `mysite-forum-db` |

## Decisions

| | |
|---|---|
| Which deployment | `mystaticsite-deployment` (anthony.bible, anthonybible.com) is built from this repo and is the one ported. The legacy `mysite-deployment` (reg.anthony.bible, `gimpyb/*` images from the Cluster repo) is **retired**, not ported |
| DB roles | created in SQL, not `google_sql_user` (those are `cloudsqlsuperuser` members). `forum_owner` NOLOGIN owns the tables; `forum_app` LOGIN gets CONNECT, SELECT, INSERT and sequence USAGE only |
| Connections | `forum_app` CONNECTION LIMIT 2. The app opens one non-persistent connection per request. When the cap is hit the forum answers 503 and the other apps on `sre-bible` are unaffected |
| Copy method | `mysql` → JSON lines → `psql \copy` + `jsonb_populate_record`, all in podman. No pgloader (amd64-only, needs schema renames) |
| Rows | copy everything, including orphans. There are no foreign keys, as in MySQL |
| Sequences | continue from MySQL `AUTO_INCREMENT` (read with `information_schema_stats_expiry=0`), never below `MAX(id)+1` |
| Rollback | the MySQL data is untouched. Until `prod` is retired, rollback is the image tag before this change plus the old Secret values (see Rollback) |

## Pre-flight findings (read-only, 2026-12-14)

- MySQL 8.0.41-google, `@@global.time_zone` = SYSTEM, `@@system_time_zone` = UTC.
  DATETIME/TIMESTAMP values are copied as UTC wall-clock time into `timestamp(0)`.
- 4 tables, all `latin1_swedish_ci`, **11 rows** in total: categories 2, users 2,
  topics 3, replies 4. No non-ASCII bytes and no NUL bytes in any text column, so
  latin1 → UTF8 is lossless.
- `AUTO_INCREMENT`: categories 3, replies 5, topics 9, users 11 (users and topics
  have gaps from deleted rows).
- 2 `topics.last_activity` values are the MySQL zero date. They become NULL
  (the column is nullable in Postgres). No page reads it.
- Orphans: 2 topics and 4 replies point at deleted users, and 1 reply at a deleted
  topic. They are copied as-is. The pages INNER JOIN on users, so they stay
  hidden, exactly as before.
- No usernames collide case-insensitively. Login compares `lower(username)`
  to keep MySQL's `_ci` behaviour.
- Passwords are unsalted MD5 (pre-existing; out of scope here).
- The live forum on anthony.bible has been down since the PHP 8.4 image dropped
  `pdo_mysql`: `/forum/` returns 503 and `/forum/register.php` shows
  `PDOException: could not find driver`. Nobody can write to MySQL through it,
  so the copy needs no write freeze for this deployment. The legacy
  reg.anthony.bible pod still serves the forum from MySQL, so stop it before
  the final copy (step 6).

## Local rehearsal (done 2026-12-14, synthetic fixtures)

The script ran top to bottom against `mysql:8.0` (loaded with the real schema
dump plus fixtures covering zero dates, orphans, quotes, backslashes, tabs,
newlines and AUTO_INCREMENT gaps) and `postgres:18`, with the admin set up
like Cloud SQL's `postgres` user (CREATEROLE/CREATEDB, **not** superuser, a
member of `cloudsqlsuperuser`). The database was pre-created as `OWNER cloudsqlsuperuser`,
which is how a Terraform-created Cloud SQL database is owned:

- `preflight bootstrap schema load verify` passed; then `reset load verify` passed again.
- Negative control: changing one reply body made `verify` print `MISMATCH replies` and exit 1.
- Re-running `load` on a non-empty target is refused.
- The forum image, connected as `forum_app`, served index, topics, topic, register,
  login (wrong-case username), create and reply. New rows took ids from AUTO_INCREMENT.
- `forum_app` gets `permission denied` for UPDATE, DELETE and CREATE TABLE. With two
  connections held, the forum returns 503 (`too many connections for role "forum_app"`).

## Operator steps

Order matters. **Merging the PR deploys it**: CI renders `k8s/` into
Mysite-deploy and ArgoCD applies it. The cloud-sql-proxy sidecar is a native
sidecar, so if its identity is broken the whole site pod (not only the forum)
fails to start. Do steps 1–5 before merging.

### 1. Terraform (database, proxy identity)

```bash
cd deploy/terraform
terraform init
terraform test     # offline contract tests (mocked providers)
terraform plan     # expect 4 to add: google_sql_database.forum, the GSA, 2 IAM members. Never an instance change.
terraform apply
```

### 2. Local tooling and proxy

```bash
# Operator laptop. ADC must be valid: gcloud auth application-default login
export WORK=$HOME/.forum-mig; mkdir -p "$WORK"; chmod 700 "$WORK"   # under $HOME so the podman VM can mount it
ADC=$HOME/.config/gcloud/application_default_credentials.json
podman pod create --name forummig
podman run -d --pod forummig --name fm-mysqlproxy -v "$ADC:/adc.json:ro" -e GOOGLE_APPLICATION_CREDENTIALS=/adc.json \
  gcr.io/cloud-sql-connectors/cloud-sql-proxy:2.22.0 --address 0.0.0.0 --port 3306 gen-lang-client-0479899208:us-central1:prod
podman run -d --pod forummig --name fm-pgproxy -v "$ADC:/adc.json:ro" -e GOOGLE_APPLICATION_CREDENTIALS=/adc.json \
  gcr.io/cloud-sql-connectors/cloud-sql-proxy:2.22.0 --address 0.0.0.0 --port 5432 gen-lang-client-0479899208:us-central1:sre-bible
```

Credentials, never echoed:

- `$WORK/my.cnf` (0600): a `[client]` section with `host=127.0.0.1`, `port=3306`,
  and `user` / `password` set to the current `FORUMDBUSER` / `FORUMDBPASS` from
  Secret `test-secret`. The MySQL user only needs SELECT.
- `PGUSER=postgres` and `PGPASSWORD`: the built-in Cloud SQL `postgres` user (it exists on
  `sre-bible`, checked 2026-12-14 with `gcloud sql users list`). It needs CREATEROLE and
  membership of `cloudsqlsuperuser`, which Cloud SQL gives it. If the password is unknown,
  first make sure nothing logs in as `postgres` (password-exchange and sre-bible use their own
  users; the news-* workloads use IAM users). Then reset it with
  `gcloud sql users set-password postgres --instance=sre-bible --prompt-for-password`.
- `FORUM_APP_PASS`: new, from `openssl rand -hex 24`. Store it straight into the Secret (step 4).

### 3. Bootstrap and schema (safe at any time; no app reads them yet)

```bash
export PGUSER=postgres PGPASSWORD=... FORUM_APP_PASS=...
forum/scripts/mysql-to-postgres.sh preflight bootstrap schema
```

`bootstrap` is idempotent and resets the `forum_app` password on every run. It
revokes PUBLIC's access to database `forum`. `forum_app` can still connect to
databases where PUBLIC keeps CONNECT (such as `postgres`), but it has no table
privileges there.

### 4. Secret `mysite-forum-db` (namespace default)

```bash
umask 077
kubectl -n default create secret generic mysite-forum-db \
  --from-literal=FORUMDBHOST=127.0.0.1 --from-literal=FORUMDBPORT=5432 \
  --from-literal=FORUMDBNAME=forum --from-literal=FORUMDBUSER=forum_app \
  --from-literal=FORUMDBPASS="$FORUM_APP_PASS" --dry-run=client -o yaml > "$WORK/mysite-forum-db.yaml"
kubectl apply -f "$WORK/mysite-forum-db.yaml"
```

The Deployment lists it after `test-secret`, so its `FORUMDB*` keys win, and
marks it `optional`, so if it is missing the forum shows 503 but the site stays up.

### 5. Copy and verify

```bash
forum/scripts/mysql-to-postgres.sh load verify
```

`verify` must print `verify OK`. If it doesn't: `CONFIRM_RESET=forum forum/scripts/mysql-to-postgres.sh reset load verify`.

### 6. Stop MySQL writers, then re-check

The legacy reg.anthony.bible pod still writes to MySQL `forum`. Stop it (this is also its retirement):

```bash
kubectl -n default scale deployment mysite-deployment --replicas=0
forum/scripts/mysql-to-postgres.sh verify     # if it reports differences: reset load verify
```

### 7. Merge the PR

CI builds the image (pdo_pgsql) and ArgoCD rolls out `mystaticsite-deployment`
with KSA `mysite`, the proxy sidecar and the Secret. Check:

```bash
kubectl -n default rollout status deploy/mystaticsite-deployment
kubectl -n default logs deploy/mystaticsite-deployment -c cloud-sql-proxy | tail
curl -s -o /dev/null -w '%{http_code}\n' https://anthony.bible/forum/                 # 200
curl -s -o /dev/null -w '%{http_code}\n' "https://anthony.bible/forum/topic.php?id=8"  # 200
kubectl -n default logs deploy/mystaticsite-deployment -c mainsite | grep -E '\[forum\]|PDO'   # nothing new
```

### 8. Retire the legacy deployment and MySQL leftovers

- Delete `mysite-deployment`, Service `registration-service`, and the `reg.anthony.bible`
  rule in Ingress `passwordexchange-ingress` (and its DNS record). Remove
  `Cluster/mysite-dev.yml` from the Cluster repo.
- Remove the stale MySQL keys from `test-secret`: `FORUMDBHOST`, `FORUMDBNAME`,
  `FORUMDBUSER`, `FORUMDBPASS`, plus the already-dead `MESSAGING*` and `TWITTERDB*`.
- Once nothing else uses `prod` (password-exchange is already moved), delete the in-cluster
  `cloudsql-proxy` Deployment and `cloudsql-proxy-service` (MySQL :3306), then retire
  the Cloud SQL instance `prod`. Take a final `mysqldump` of `forum` first if you want an archive.
- password-exchange's connection budget table (`deploy/terraform/README.md` there) should
  gain a forum row: `forum_app` CONNECTION LIMIT 2. That puts worst-case caps at 20 of
  about 19 usable connections. Real use is far below that, and the forum is the one that gets refused.

### Cleanup

```bash
podman pod rm -f forummig
rm -rf "$WORK"     # holds my.cnf, exports with user rows, the Secret file
```

## Rollback

Until `prod` is retired: revert the merge (CI redeploys the previous image),
then `kubectl -n default delete secret mysite-forum-db`. Note that the previous
image cannot talk to MySQL either (no `pdo_mysql`), so in practice the fix is
forward. Posts made on Postgres after cutover are not copied back.
