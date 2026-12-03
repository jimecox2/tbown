#!/usr/bin/env bash
# deploy.sh — tbactivity stack (container tbactivity). Same steps as every stack: ../scripts/deploy-common.sh.
# The first time, it makes the activity database and its login role on tbpgdb (tbactivity makes its tables).
# The apps keep working without this container: they drop their events while it is away.
cd "$(dirname "$0")" || exit 1
STACK_IMAGE=jimecox807/tbactivity
STACK_TAG_VAR=TBACTIVITY_TAG
STACK_CONTAINER=tbactivity
STACK_REQUIRED="ACTIVITY_DB_PASSWORD ACTIVITY_INGEST_KEY ACTIVITY_IP_SALT"   # STRAPI_READ_TOKEN empty = no user sync

val() { grep -hE "^$1=" .env.local .secrets.env | tail -1 | cut -d= -f2-; }

# Its own database on tbpgdb, never tbbe's. An existing role keeps its password: it must be the one in
# secrets.env (ACTIVITY_DB_PASSWORD).
activity_database() {
  local db usr pw super as u
  db=$(val ACTIVITY_DB_NAME); usr=$(val ACTIVITY_DB_USER); pw=$(val ACTIVITY_DB_PASSWORD)
  [ "$db" != strapi ] || { echo "ACTIVITY_DB_NAME must not be tbbe's database 'strapi'."; return 1; }
  super=$(grep -s '^POSTGRES_USER=' ../postgres/.env.local | cut -d= -f2-)
  as=""
  for u in "$super" postgres; do
    [ -n "$u" ] && docker exec tbpgdb psql -U "$u" -d postgres -Atc 'select 1' >/dev/null 2>&1 && { as=$u; break; }
  done
  [ -n "$as" ] || { echo "Cannot log in to tbpgdb as ${super:-?} or postgres through its local socket: docker logs tbpgdb"; return 1; }
  if [ "$(docker exec tbpgdb psql -U "$as" -d postgres -Atc "select 1 from pg_roles where rolname = '$usr'")" != 1 ]; then
    docker exec -i tbpgdb psql -v ON_ERROR_STOP=1 -U "$as" -d postgres -v usr="$usr" -v pw="$pw" >/dev/null <<'SQL' || return 1
CREATE ROLE :"usr" LOGIN PASSWORD :'pw';
SQL
    echo "  Made the database role $usr on tbpgdb."
  fi
  if [ "$(docker exec tbpgdb psql -U "$as" -d postgres -Atc "select 1 from pg_database where datname = '$db'")" != 1 ]; then
    docker exec -i tbpgdb psql -v ON_ERROR_STOP=1 -U "$as" -d postgres -v db="$db" -v usr="$usr" >/dev/null <<'SQL' || return 1
CREATE DATABASE :"db" OWNER :"usr";
REVOKE ALL ON DATABASE :"db" FROM PUBLIC;
SQL
    echo "  Made the database $db on tbpgdb (empty: tbactivity creates its tables on first start)."
  fi
  docker exec -e PGPASSWORD="$pw" tbpgdb psql -h 127.0.0.1 -U "$usr" -d "$db" -Atc 'select 1' >/dev/null 2>&1 || {
    echo "The role $usr on tbpgdb does not accept the password in secrets.env (ACTIVITY_DB_PASSWORD)."
    echo "  Put the right one in \$TB/secrets.env and run bash ../scripts/03-make-passwords.sh, or set the role to"
    echo "  the one in secrets.env (data kept): bash ../scripts/08-reset-db-passwords.sh"
    return 1; }
  echo "  Database $db on tbpgdb accepts $usr."
}

stack_check() {
  docker inspect -f '{{.State.Status}}' tbpgdb 2>/dev/null | grep -q running || { echo "Start the database first: cd ../postgres && ./deploy.sh"; return 1; }
  activity_database
}

stack_after() {
  [ -n "$(val STRAPI_READ_TOKEN)" ] || echo "  NOTE: STRAPI_READ_TOKEN is empty - no account list or account_created events. Make a read-only"
  [ -n "$(val STRAPI_READ_TOKEN)" ] || echo "        Strapi API token (Users-permissions User: find, findOne), paste it in \$TB/secrets.env, then ../deploy-all.sh"
}

. ../scripts/deploy-common.sh
