#!/usr/bin/env bash
# Copy the forum from MySQL (Cloud SQL `prod`, database `forum`) to Postgres
# (Cloud SQL `sre-bible`, database `forum`). Runbook: forum/docs/mysql-to-postgres.md
#
#   forum/scripts/mysql-to-postgres.sh <stage> [<stage> ...]
#
# Stages (run in this order; each is safe to re-run):
#   preflight  read-only MySQL checks: version, UTC, row counts, zero dates,
#              AUTO_INCREMENT. Changes nothing.
#   bootstrap  create database forum (if missing), roles forum_owner (NOLOGIN)
#              and forum_app (LOGIN, CONNECTION LIMIT 2), lock the database down.
#   schema     load forum/sql/postgres-schema.sql (skipped if tables exist).
#   load       export MySQL rows as JSON lines, insert them in one transaction,
#              set identity sequences from MySQL AUTO_INCREMENT. Refuses to run
#              if any target table already has rows.
#   verify     re-export MySQL and diff every row against Postgres, check counts
#              and sequences. Exit 1 on any difference. Prints counts only.
#   reset      TRUNCATE the four tables (rehearsal / retry only). Needs
#              CONFIRM_RESET=forum.
#
# Every client runs in a container inside podman pod $POD, so 127.0.0.1 means
# the pod (cloud-sql-proxy containers, or local rehearsal servers).
#
# Environment:
#   WORK            private dir for exports (default $HOME/.forum-mig, mode 700).
#                   Must be under $HOME on macOS so the podman VM can mount it.
#   POD             podman pod name (default forummig)
#   MYSQL_CNF       MySQL client option file with host/port/user/password
#                   (default $WORK/my.cnf, mode 600)
#   MYSQL_DB        source database (default forum)
#   PGHOST PGPORT   Postgres address inside the pod (default 127.0.0.1 5432)
#   PGUSER PGPASSWORD  admin login for bootstrap/schema/load/verify/reset
#                   (on Cloud SQL: the built-in `postgres` user)
#   PG_DB           target database (default forum)
#   FORUM_APP_PASS  password to set on forum_app (bootstrap only)
#   MYSQL_IMAGE PG_IMAGE  client images (defaults pinned below)
set -euo pipefail

WORK=${WORK:-$HOME/.forum-mig}
POD=${POD:-forummig}
MYSQL_CNF=${MYSQL_CNF:-$WORK/my.cnf}
MYSQL_DB=${MYSQL_DB:-forum}
PG_DB=${PG_DB:-forum}
export PGHOST=${PGHOST:-127.0.0.1} PGPORT=${PGPORT:-5432}
MYSQL_IMAGE=${MYSQL_IMAGE:-docker.io/library/mysql:8.0}
PG_IMAGE=${PG_IMAGE:-docker.io/library/postgres:18}
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
SCHEMA_SQL=${SCHEMA_SQL:-$SCRIPT_DIR/../sql/postgres-schema.sql}
TABLES=(categories users topics replies)

die() { echo "ERROR: $*" >&2; exit 1; }
log() { echo "[$(date -u +%H:%M:%S)] $*" >&2; }

[[ -d $WORK ]] || { mkdir -p "$WORK"; chmod 700 "$WORK"; }
umask 077

# MySQL client in the pod. Option file is mounted read-only; nothing on argv.
my() {
  [[ -r $MYSQL_CNF ]] || die "MYSQL_CNF $MYSQL_CNF not readable"
  podman run --rm -i --pod "$POD" -v "$MYSQL_CNF:/my.cnf:ro" "$MYSQL_IMAGE" \
    mysql --defaults-extra-file=/my.cnf --batch --raw --skip-column-names \
    --default-character-set=utf8mb4 "$MYSQL_DB" "$@" 2> >(grep -v 'Using a password' >&2)
}

# psql in the pod, $WORK mounted at /work. PGPASSWORD is passed by name only.
pg() {
  local db=$1; shift
  [[ -n ${PGUSER:-} && -n ${PGPASSWORD:-} ]] || die "PGUSER and PGPASSWORD must be set"
  podman run --rm -i --pod "$POD" -v "$WORK:/work" \
    -e PGHOST -e PGPORT -e PGUSER -e PGPASSWORD -e PGSSLMODE=disable \
    "$PG_IMAGE" psql -X -q -v ON_ERROR_STOP=1 -d "$db" "$@"
}

# One JSON object per row, keys = Postgres column names. Dates are rendered
# as plain 'YYYY-MM-DD HH:MM:SS' strings; MySQL zero dates become null.
dt() { echo "IF(CAST($1 AS CHAR) LIKE '0000-00-00%', NULL, DATE_FORMAT($1, '%Y-%m-%d %H:%i:%s'))"; }
export_sql() {
  case $1 in
    categories) echo "SELECT JSON_OBJECT('id',id,'name',name,'description',description) FROM categories ORDER BY id" ;;
    users)      echo "SELECT JSON_OBJECT('id',id,'name',name,'email',email,'avatar',avatar,'username',username,'password',password,'about',about,'last_activity',$(dt last_activity),'join_date',$(dt join_date)) FROM users ORDER BY id" ;;
    topics)     echo "SELECT JSON_OBJECT('id',id,'category_id',category_id,'user_id',user_id,'title',title,'body',body,'last_activity',$(dt last_activity),'create_date',$(dt create_date)) FROM topics ORDER BY id" ;;
    replies)    echo "SELECT JSON_OBJECT('id',id,'topic_id',topic_id,'user_id',user_id,'body',body,'create_date',$(dt create_date)) FROM replies ORDER BY id" ;;
  esac
}

export_rows() {   # -> $WORK/<table>.jsonl (+ auto_increment.tsv)
  local t
  for t in "${TABLES[@]}"; do
    my -e "$(export_sql "$t")" > "$WORK/$t.jsonl"
    log "exported $t: $(wc -l < "$WORK/$t.jsonl" | tr -d ' ') rows"
  done
  # information_schema caches AUTO_INCREMENT for a day unless the expiry is 0.
  my -e "SET SESSION information_schema_stats_expiry=0;
         SELECT table_name, COALESCE(auto_increment,1) FROM information_schema.tables
         WHERE table_schema=DATABASE() ORDER BY table_name" > "$WORK/auto_increment.tsv"
}

# psql snippet: stage each export into temp table stage_<t>(doc jsonb).
# CSV with control-character quote/delimiter reads each line verbatim; JSON
# already escapes control characters, so a row is always exactly one line.
stage_sql() {
  local t
  for t in "${TABLES[@]}"; do
    cat <<SQL
CREATE TEMP TABLE stage_$t (doc jsonb NOT NULL);
\\copy stage_$t (doc) FROM '/work/$t.jsonl' WITH (FORMAT csv, QUOTE E'\\x01', DELIMITER E'\\x02')
SQL
  done
}

stage_preflight() {
  log "MySQL version / time zone (must be UTC: DATETIME/TIMESTAMP are copied as wall-clock UTC)"
  my -e "SELECT VERSION(), @@global.time_zone, @@system_time_zone, @@session.time_zone"
  local tz
  tz=$(my -e "SELECT IF(@@global.time_zone IN ('+00:00','UTC') OR (@@global.time_zone='SYSTEM' AND @@system_time_zone='UTC'),'ok','bad')")
  [[ $tz == ok ]] || die "MySQL server time zone is not UTC; timestamps would shift"
  log "row counts, max id, AUTO_INCREMENT"
  my -e "SET SESSION information_schema_stats_expiry=0;
    SELECT t.table_name, t.table_collation, t.auto_increment,
      CASE t.table_name WHEN 'categories' THEN (SELECT COUNT(*) FROM categories)
        WHEN 'users' THEN (SELECT COUNT(*) FROM users) WHEN 'topics' THEN (SELECT COUNT(*) FROM topics)
        WHEN 'replies' THEN (SELECT COUNT(*) FROM replies) END AS row_count
    FROM information_schema.tables t WHERE t.table_schema=DATABASE() ORDER BY t.table_name"
  log "zero dates (become NULL; only topics.last_activity is nullable in Postgres)"
  my -e "SELECT 'topics.last_activity', COUNT(*) FROM topics WHERE CAST(last_activity AS CHAR) LIKE '0000-00-00%'
    UNION ALL SELECT 'topics.create_date', COUNT(*) FROM topics WHERE CAST(create_date AS CHAR) LIKE '0000-00-00%'
    UNION ALL SELECT 'users.last_activity', COUNT(*) FROM users WHERE CAST(last_activity AS CHAR) LIKE '0000-00-00%'
    UNION ALL SELECT 'users.join_date', COUNT(*) FROM users WHERE CAST(join_date AS CHAR) LIKE '0000-00-00%'
    UNION ALL SELECT 'replies.create_date', COUNT(*) FROM replies WHERE CAST(create_date AS CHAR) LIKE '0000-00-00%'"
  log "usernames that collide case-insensitively (login uses lower(username))"
  my -e "SELECT LOWER(username), COUNT(*) FROM users GROUP BY LOWER(username) HAVING COUNT(*) > 1"
  log "preflight done"
}

stage_bootstrap() {
  [[ -n ${FORUM_APP_PASS:-} ]] || die "FORUM_APP_PASS must be set (e.g. openssl rand -hex 24)"
  log "database $PG_DB and roles (as $PGUSER)"
  # Roles are cluster-wide; create them from the always-present postgres db.
  podman run --rm -i --pod "$POD" \
    -e PGHOST -e PGPORT -e PGUSER -e PGPASSWORD -e PGSSLMODE=disable -e FORUM_APP_PASS \
    "$PG_IMAGE" sh -c 'psql -X -q -v ON_ERROR_STOP=1 -d postgres -v app_pass="$FORUM_APP_PASS" -v db="$0"' "$PG_DB" <<'SQL'
SELECT format('CREATE DATABASE %I', :'db')
  WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'db') \gexec
SELECT 'CREATE ROLE forum_owner NOLOGIN'
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'forum_owner') \gexec
SELECT 'CREATE ROLE forum_app LOGIN'
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'forum_app') \gexec
ALTER ROLE forum_app NOINHERIT CONNECTION LIMIT 2;
-- Must stay a plain login role: no superuser, CREATEDB, CREATEROLE or role memberships.
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'forum_app'
             AND (rolsuper OR rolcreatedb OR rolcreaterole OR rolbypassrls))
     OR EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid = m.member
                WHERE r.rolname = 'forum_app') THEN
    RAISE EXCEPTION 'forum_app is not least-privilege (attributes or role memberships); fix by hand';
  END IF;
END $$;
SELECT format('ALTER ROLE forum_app PASSWORD %L', :'app_pass') \gexec
-- PG16+: the creator holds ADMIN on the roles it made, but must opt in to SET
-- ROLE forum_owner (used by the schema file).
SELECT format('GRANT forum_owner TO %I WITH SET TRUE, INHERIT FALSE', current_user)
  WHERE NOT pg_has_role(current_user, 'forum_owner', 'SET') \gexec
SELECT format('REVOKE ALL ON DATABASE %I FROM PUBLIC', :'db') \gexec
SELECT format('GRANT CONNECT ON DATABASE %I TO forum_app', :'db') \gexec
-- forum_owner never logs in; TEMPORARY lets load/verify stage rows under SET ROLE.
SELECT format('GRANT TEMPORARY ON DATABASE %I TO forum_owner', :'db') \gexec
SQL
  pg "$PG_DB" <<'SQL'
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT USAGE, CREATE ON SCHEMA public TO forum_owner;
GRANT USAGE ON SCHEMA public TO forum_app;
SQL
  log "bootstrap done"
}

stage_schema() {
  local n
  n=$(pg "$PG_DB" -At -c "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename IN ('categories','users','topics','replies')")
  if [[ $n == 4 ]]; then log "schema already present, skipping"; return; fi
  [[ $n == 0 ]] || die "found $n of 4 forum tables; fix by hand (partial schema)"
  pg "$PG_DB" < "$SCHEMA_SQL"
  log "schema loaded"
}

stage_load() {
  export_rows
  { echo 'BEGIN;'
    echo "SET ROLE forum_owner;"
    cat <<'SQL'
DO $$ BEGIN
  IF (SELECT count(*) FROM categories) + (SELECT count(*) FROM users)
   + (SELECT count(*) FROM topics) + (SELECT count(*) FROM replies) > 0 THEN
    RAISE EXCEPTION 'target tables are not empty; run the reset stage first (rehearsal only)';
  END IF;
END $$;
SQL
    stage_sql
    for t in "${TABLES[@]}"; do
      echo "INSERT INTO $t SELECT r.* FROM stage_$t s, jsonb_populate_record(NULL::$t, s.doc) r ORDER BY r.id;"
    done
    echo "CREATE TEMP TABLE auto_inc (table_name text, next_id bigint);"
    echo "\\copy auto_inc FROM '/work/auto_increment.tsv'"
    cat <<'SQL'
-- Continue from MySQL AUTO_INCREMENT (ids of deleted rows are never reused),
-- and never below MAX(id)+1.
DO $$ DECLARE r record; nxt bigint; BEGIN
  FOR r IN SELECT * FROM auto_inc WHERE table_name IN ('categories','users','topics','replies') LOOP
    EXECUTE format('SELECT greatest(%s, coalesce(max(id),0) + 1) FROM %I', r.next_id, r.table_name) INTO nxt;
    PERFORM setval(pg_get_serial_sequence(r.table_name, 'id'), nxt, false);
  END LOOP;
END $$;
RESET ROLE;
COMMIT;
SQL
  } | pg "$PG_DB"
  log "load committed"
}

stage_verify() {
  export_rows
  local out
  out=$({ echo "SET ROLE forum_owner;"
    stage_sql
    echo "CREATE TEMP TABLE auto_inc (table_name text, next_id bigint);"
    echo "\\copy auto_inc FROM '/work/auto_increment.tsv'"
    for t in "${TABLES[@]}"; do
      cat <<SQL
WITH src AS (SELECT r.* FROM stage_$t s, jsonb_populate_record(NULL::$t, s.doc) r)
SELECT '$t', (SELECT count(*) FROM src), (SELECT count(*) FROM $t),
  (SELECT count(*) FROM (SELECT * FROM src EXCEPT ALL SELECT * FROM $t) a),
  (SELECT count(*) FROM (SELECT * FROM $t EXCEPT ALL SELECT * FROM src) b),
  (SELECT CASE WHEN is_called THEN last_value + 1 ELSE last_value END FROM ${t}_id_seq),
  (SELECT next_id FROM auto_inc WHERE table_name='$t');
SQL
    done; } | pg "$PG_DB" -At -F ' ')
  local bad=0 t src dst miss extra seq ai
  printf '%-11s %6s %6s %8s %6s %8s %8s\n' table mysql pg missing extra pg_next mysql_ai
  while read -r t src dst miss extra seq ai; do
    printf '%-11s %6s %6s %8s %6s %8s %8s\n' "$t" "$src" "$dst" "$miss" "$extra" "$seq" "$ai"
    [[ $src == "$dst" && $miss == 0 && $extra == 0 && $seq -ge $ai ]] || { echo "MISMATCH $t" >&2; bad=1; }
  done <<< "$out"
  (( bad == 0 )) || die "verify failed"
  log "verify OK: every row matches, sequences >= AUTO_INCREMENT"
}

stage_reset() {
  [[ ${CONFIRM_RESET:-} == forum ]] || die "reset truncates the forum tables; set CONFIRM_RESET=forum"
  pg "$PG_DB" -c "SET ROLE forum_owner; TRUNCATE categories, users, topics, replies RESTART IDENTITY;"
  log "tables truncated"
}

(( $# > 0 )) || { sed -n '2,40p' "$0"; exit 2; }
for s in "$@"; do
  case $s in
    preflight|bootstrap|schema|load|verify|reset) "stage_$s" ;;
    *) die "unknown stage: $s" ;;
  esac
done
