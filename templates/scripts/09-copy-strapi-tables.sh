#!/usr/bin/env bash
# 09-copy-strapi-tables.sh — copy Strapi users, organisations, orders and timebars (pubsets) from one
# server to another, with the link tables that join them. Nothing else in the target database changes.
#
#   On the source server:  bash $TB/scripts/09-copy-strapi-tables.sh export
#                          (writes ~/strapi-4tables-<date>.dump; copy it to the target with scp)
#   On the target server:  bash $TB/scripts/09-copy-strapi-tables.sh import ~/strapi-4tables-<date>.dump
#
# Import: 1. full backup (05-backup.sh)  2. loads the dump into a side schema "mig"  3. shows the plan and
# asks you to type COPY  4. stops Strapi  5. in ONE transaction: empties the tables, copies the rows,
# checks every row arrived, resets the id sequences  6. starts Strapi, drops "mig".
# Any error rolls the whole copy back; the target is then as it was.
#
# Tables (Strapi 5 keeps every relation in a link table, *_lnk):
#   copied   up_users, organisations, orders, timebars, and every link table between them or to
#            up_roles / products (role and product ids are matched by role type and product_code,
#            because ids differ between servers)
#   emptied  link tables from other content to these four (events, dashboard sources, notifications):
#            they would point at the wrong rows after the copy
#   not kept created_by_id / updated_by_id (admin users differ by server) and profile photos
#            (files_related_mph rows of these four types)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"   # the environment folder ($TB)
[ "$(id -u)" -ne 0 ] || { echo "Run this WITHOUT sudo, as your admin user."; exit 1; }
docker info >/dev/null 2>&1 || { echo "Cannot use Docker as $USER."; exit 1; }
set -a; . "$ROOT/postgres/.env.local"; set +a
SU="$POSTGRES_USER"; DB="$STRAPI_DB_NAME"

MAIN="up_users organisations orders timebars"
HELPERS="up_roles products"                    # read only, to match role and product ids
MAIN_SQL="'up_users','organisations','orders','timebars'"
TMPDB=strapi_copy_tmp

q()  { docker exec tbpgdb psql -U "$SU" -d "${2:-$DB}" -v ON_ERROR_STOP=1 -Atq -c "set client_min_messages=warning" -c "$1"; }

# link tables with a foreign key to one of the four (in schema public)
link_tables() {
  q "select distinct t.relname from pg_constraint c join pg_class t on t.oid=c.conrelid
     join pg_class r on r.oid=c.confrelid join pg_namespace n on n.oid=t.relnamespace
     where c.contype='f' and n.nspname='public' and r.relname in ($MAIN_SQL)
       and t.relname not in ($MAIN_SQL) order by 1"
}

# ---------------------------------------------------------------------------------------------- export
if [ "${1:-}" = export ]; then
  OUT="${2:-$HOME/strapi-4tables-$(date +%Y-%m-%d_%H%M).dump}"
  for t in $MAIN $HELPERS; do
    [ "$(q "select to_regclass('public.$t') is not null")" = t ] || { echo "No table public.$t in $DB"; exit 1; }
  done
  LINKS=$(link_tables)
  ALL="$MAIN $HELPERS $LINKS"
  IN=$(printf "'%s'," $ALL); IN=${IN%,}
  SEQS=$(q "select s.relname from pg_class s join pg_depend d on d.objid=s.oid and d.deptype='a'
            join pg_class t on t.oid=d.refobjid join pg_namespace n on n.oid=t.relnamespace
            where s.relkind='S' and n.nspname='public' and t.relname in ($IN)")
  args=(); for t in $ALL $SEQS; do args+=(-t "public.$t"); done
  echo "== Rows on this server"
  for t in $ALL; do printf '  %-45s %s\n' "$t" "$(q "select count(*) from public.$t")"; done
  docker exec tbpgdb pg_dump -U "$SU" -d "$DB" -Fc --no-owner --no-acl "${args[@]}" > "$OUT"
  chmod 600 "$OUT"
  echo "Wrote $OUT ($(du -h "$OUT" | cut -f1)). Copy it to the target server with scp."
  exit 0
fi

# ---------------------------------------------------------------------------------------------- import
[ "${1:-}" = import ] && [ -n "${2:-}" ] || { sed -n '2,10p' "$0"; exit 1; }
DUMP="$2"
[ -f "$DUMP" ] || { echo "No such file: $DUMP"; exit 1; }
head -c 5 "$DUMP" | grep -q PGDMP || { echo "$DUMP is not a pg_dump -Fc file."; exit 1; }

echo "== 1. Backup of this server (05-backup.sh)"
bash "$ROOT/scripts/05-backup.sh"

echo "== 2. Loading $DUMP into schema mig (side copy, Strapi does not read it)"
q "drop database if exists $TMPDB with (force)" postgres
q "create database $TMPDB" postgres
# pre-data + data only: tables and rows, no indexes or foreign keys (their targets are not in the dump)
docker exec -i tbpgdb pg_restore -U "$SU" -d "$TMPDB" --no-owner --no-acl \
  --section=pre-data --section=data < "$DUMP" \
  || echo "  (pg_restore warnings above; the row counts below show what loaded)"
q "alter schema public rename to mig" "$TMPDB"
q "drop schema if exists mig cascade"
docker exec tbpgdb pg_dump -U "$SU" -d "$TMPDB" -n mig -Fc \
  | docker exec -i tbpgdb pg_restore -U "$SU" -d "$DB" --no-owner --no-acl
q "drop database $TMPDB" postgres

has() { [ "$(q "select to_regclass('$1') is not null")" = t ]; }
for t in $MAIN $HELPERS; do has "mig.$t" || { echo "The dump has no table $t."; exit 1; }; done

# columns of a table, one per line
cols() { q "select column_name from information_schema.columns where table_schema='$1' and table_name='$2' order by ordinal_position"; }
# "column<TAB>referenced table" for each single-column foreign key of public.<table>
fks() {
  q "select a.attname, r.relname from pg_constraint c join pg_class t on t.oid=c.conrelid
     join pg_namespace n on n.oid=t.relnamespace join pg_class r on r.oid=c.confrelid
     join pg_attribute a on a.attrelid=c.conrelid and a.attnum=c.conkey[1]
     where c.contype='f' and n.nspname='public' and t.relname='$1'" | tr '|' '\t'
}
common() { comm -12 <(cols public "$1" | sort) <(cols mig "$1" | sort); }
inlist() { case " $2 " in *" $1 "*) return 0;; esac; return 1; }

COPY_LINKS=""; CLEAR_LINKS=""
for L in $(link_tables); do
  ok=1
  while IFS=$'\t' read -r _ rt; do inlist "$rt" "$MAIN $HELPERS" || ok=0; done < <(fks "$L")
  if [ "$ok" = 1 ] && has "mig.$L"; then COPY_LINKS+=" $L"; else CLEAR_LINKS+=" $L"; fi
done

SQL=$(mktemp); trap 'rm -f "$SQL"' EXIT
{
  echo "\\set ON_ERROR_STOP on"; echo "SET client_min_messages = warning;"
  echo "TRUNCATE $(echo $MAIN $COPY_LINKS $CLEAR_LINKS | sed 's/\([a-z0-9_]\+\)/public.\1/g; s/ /, /g') RESTART IDENTITY;"
  has public.files_related_mph && echo "DELETE FROM public.files_related_mph WHERE related_type IN
    ('plugin::users-permissions.user','api::organisation.organisation','api::order.order','api::timebar.timebar');"

  for T in $MAIN $COPY_LINKS; do
    sel=(); ins=(); joins=""; n=0
    declare -A ref=()
    while IFS=$'\t' read -r c r; do [ -n "$c" ] && ref[$c]=$r; done < <(fks "$T")
    for c in $(common "$T"); do
      r="${ref[$c]:-}"
      if [ -z "$r" ] || inlist "$r" "$MAIN"; then sel+=("m.\"$c\""); ins+=("\"$c\"")
      elif [ "$r" = up_roles ]; then n=$((n+1))
        joins+=" JOIN mig.up_roles s$n ON s$n.id = m.\"$c\" JOIN public.up_roles d$n ON d$n.type = s$n.type"
        sel+=("d$n.id"); ins+=("\"$c\"")
      elif [ "$r" = products ]; then n=$((n+1))
        joins+=" JOIN mig.products s$n ON s$n.id = m.\"$c\" JOIN public.products d$n ON d$n.product_code = s$n.product_code
                 AND (d$n.published_at IS NULL) = (s$n.published_at IS NULL) AND d$n.locale IS NOT DISTINCT FROM s$n.locale"
        sel+=("d$n.id"); ins+=("\"$c\"")
      fi   # any other target (admin_users ...): column left empty
    done
    unset ref
    echo "INSERT INTO public.$T ($(IFS=,; echo "${ins[*]}")) SELECT $(IFS=,; echo "${sel[*]}") FROM mig.$T m$joins;"
    echo "DO \$\$ DECLARE a bigint; b bigint; BEGIN
      SELECT count(*) INTO a FROM public.$T; SELECT count(*) INTO b FROM mig.$T;
      IF a <> b THEN RAISE EXCEPTION '$T: only % of % rows copied (a role or product missing here?)', a, b; END IF;
    END \$\$;"
    echo "SELECT setval(pg_get_serial_sequence('public.$T','id'), COALESCE((SELECT max(id) FROM public.$T),0)+1, false);"
  done
} > "$SQL"

echo
echo "== 3. Plan for database $DB on $(hostname)"
printf '  %-45s %10s %10s\n' TABLE "NOW HERE" "FROM DUMP"
for T in $MAIN $COPY_LINKS; do
  printf '  %-45s %10s %10s\n' "$T" "$(q "select count(*) from public.$T")" "$(q "select count(*) from mig.$T")"
done
for T in $CLEAR_LINKS; do printf '  %-45s %10s %10s\n' "$T" "$(q "select count(*) from public.$T")" "emptied"; done
for T in $(q "select table_name from information_schema.tables where table_schema='mig' order by 1"); do
  inlist "$T" "$MAIN $HELPERS $COPY_LINKS $CLEAR_LINKS" || echo "  (in the dump but not here, skipped: $T)"
done
echo
read -r -p "Replace these rows on $(hostname)? Type COPY to go on: " ans
[ "$ans" = COPY ] || { q "drop schema mig cascade"; echo "Stopped. Nothing changed (schema mig dropped)."; exit 1; }

echo "== 4. Stopping Strapi"
(cd "$ROOT/tbbe" && docker compose stop)
trap 'rm -f "$SQL"; echo "== Starting Strapi"; (cd "$ROOT/tbbe" && docker compose start)' EXIT

echo "== 5. Copying (one transaction)"
if docker exec -i tbpgdb psql -U "$SU" -d "$DB" -q -o /dev/null -v ON_ERROR_STOP=1 --single-transaction < "$SQL"; then
  q "drop schema mig cascade"
  q "analyze"
  echo "Copy OK. Rows now:"
  for T in $MAIN; do printf '  %-20s %s\n' "$T" "$(q "select count(*) from public.$T")"; done
else
  echo "Copy FAILED and was rolled back: the tables are as they were. Schema mig is kept for a look"
  echo "(drop it with: docker exec tbpgdb psql -U $SU -d $DB -c 'drop schema mig cascade')."
  exit 1
fi
