#!/usr/bin/env bash
# deploy.sh — tbtrend stack (container tbtrend-strapi, Project trends). Same steps as every stack:
# ../scripts/deploy-common.sh. The first time, it makes the trend database and its login role on tbpgdb.
# Timebars Cloud keeps working without it: only trend capture and the Trends pages stop.
cd "$(dirname "$0")" || exit 1
STACK_IMAGE=jimecox807/tbtrend-strapi
STACK_TAG_VAR=TBTREND_TAG
STACK_CONTAINER=tbtrend-strapi
STACK_REQUIRED="DATABASE_PASSWORD APP_KEYS API_TOKEN_SALT ADMIN_JWT_SECRET TRANSFER_TOKEN_SALT JWT_SECRET ENCRYPTION_KEY"

ADMIN_HOST=$(grep -s '^TREND_ADMIN_HOST=' ../environment.env | cut -d= -f2-)

val() { grep -hE "^$1=" .env.local .secrets.env | tail -1 | cut -d= -f2-; }

# The trend Strapi's own database on tbpgdb, never tbbe's. An existing role keeps its password: it must be the one
# in secrets.env (TBTREND_DB_PASSWORD).
trend_database() {
  local db usr pw super as u
  db=$(val DATABASE_NAME); usr=$(val DATABASE_USERNAME); pw=$(val DATABASE_PASSWORD)
  [ "$db" != strapi ] || { echo "DATABASE_NAME must not be tbbe's database 'strapi' (Strapi 5 would migrate it)."; return 1; }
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
    echo "  Made the database $db on tbpgdb (empty: Strapi creates its tables on first start)."
  fi
  docker exec -e PGPASSWORD="$pw" tbpgdb psql -h 127.0.0.1 -U "$usr" -d "$db" -Atc 'select 1' >/dev/null 2>&1 || {
    echo "The role $usr on tbpgdb does not accept the password in secrets.env (TBTREND_DB_PASSWORD)."
    echo "  Put the right one in \$TB/secrets.env and run bash ../scripts/03-make-passwords.sh, or set the role to"
    echo "  the one in secrets.env (data kept): bash ../scripts/08-reset-db-passwords.sh"
    return 1; }
  echo "  Database $db on tbpgdb accepts $usr."
}

stack_check() {
  docker inspect -f '{{.State.Status}}' tbpgdb 2>/dev/null | grep -q running || { echo "Start the database first: cd ../postgres && ./deploy.sh"; return 1; }
  trend_database
}

stack_after() {
  local code
  code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:1340/_health)
  [ "$code" = 204 ] && echo "  Trend Strapi /_health answers 204 (admin: $(val PUBLIC_URL)/admin$([ -z "$ADMIN_HOST" ] && echo " through ssh -N -L 1340:127.0.0.1:1340 <server>"))" \
    || echo "  WARNING: trend Strapi /_health answered $code"
  grep -q '^TREND_STRAPI_TOKEN=.\+' ../secrets.env 2>/dev/null || {
    echo "  NOTE: TREND_STRAPI_TOKEN is empty - Timebars Cloud cannot store snapshots yet. In the trend Strapi's admin make the"
    echo "        first admin user, then Settings -> API Tokens -> Full access; paste it in \$TB/secrets.env, then ../deploy-all.sh"; }
}

. ../scripts/deploy-common.sh
