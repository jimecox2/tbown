#!/usr/bin/env bash
# 06-health-check.sh — is everything up, and on which tags? Read-only. In the environment folder, any time:
#   bash scripts/06-health-check.sh
ok()   { printf '  \033[32mOK\033[0m    %s\n' "$1"; }
bad()  { printf '  \033[31mFAIL\033[0m  %s\n' "$1"; FAIL=1; }
FAIL=0
docker info >/dev/null 2>&1 || { echo "Cannot use Docker as $USER. Log out and back in after scripts/01-install-docker.sh (id -nG must list docker)."; exit 1; }
ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"   # the environment folder this script lives in
PROXY=$(grep -s '^PROXY=' "$ROOT/environment.env" | cut -d= -f2-)
LISTEN_IP=$(grep -s '^LISTEN_IP=' "$ROOT/environment.env" | cut -d= -f2-); LISTEN_IP=${LISTEN_IP:-127.0.0.1}   # where the apps listen
echo "Environment: $(grep -s '^ENVIRONMENT=' "$ROOT/environment.env" | cut -d= -f2-)  (proxy: ${PROXY:-?})"
echo "Containers (running tag / tag in VERSION.md):"
BLOG=$([ -d "$ROOT/tbblog" ] && echo yes)
pairs="postgres:tbpgdb tbbe:tbbe tbactivity:tbactivity tbwww:tbwwwp tbhelp:tbhelpapp tbrun:tbrun"
[ -n "$BLOG" ] && pairs="$pairs tbblog:tbblog-strapi tbblog:tbblog-web"
TREND=$([ -d "$ROOT/tbtrend" ] && echo yes)
[ -n "$TREND" ] && pairs="$pairs tbtrend:tbtrend-strapi"
for pair in $pairs; do
  stack=${pair%%:*}; c=${pair#*:}
  s=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$c" 2>/dev/null) || s=missing
  img=$(docker inspect -f '{{.Config.Image}}' "$c" 2>/dev/null); tag=${img##*:}
  listed=$(awk -F'|' -v img="\`${img%:*}\`" '$3 ~ img {gsub(/[ `]/,"",$4); if ($4 ~ /^[0-9A-Za-z][0-9A-Za-z._-]*$/) print $4; exit}' "$ROOT/VERSION.md" 2>/dev/null)
  note=""; [ -n "$listed" ] && [ "$tag" != "$listed" ] && note="  (VERSION.md: $listed)"
  case "$s" in healthy|running) ok "$c $s, ${tag:-?}$note" ;; *) bad "$c $s - cd $ROOT/$stack && ./deploy.sh" ;; esac
done
if [ "$PROXY" = caddy ]; then   # deploy-all.sh does not start the proxy, so a stopped one is only a note
  s=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' tbproxy 2>/dev/null) || s="not running"
  case "$s" in healthy|running) ok "tbproxy $s" ;; *) printf '  \033[33m--\033[0m    %s\n' "tbproxy $s (start it: cd $ROOT/proxy && ./deploy.sh)" ;; esac
fi
docker network inspect tbnet >/dev/null 2>&1 && ok "network tbnet" || bad "network tbnet missing - ./deploy-all.sh"
echo "Services (this machine):"
docker exec tbpgdb pg_isready -q 2>/dev/null && ok "PostgreSQL accepting connections" || bad "PostgreSQL"
code=$(curl -s -o /dev/null -w '%{http_code}' http://$LISTEN_IP:1337/_health); [ "$code" = 204 ] && ok "Strapi /_health" || bad "Strapi /_health ($code)"
code=$(curl -s -o /dev/null -w '%{http_code}' http://$LISTEN_IP:3001/);        [ "$code" = 200 ] && ok "Website" || bad "Website ($code)"
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{}' http://$LISTEN_IP:3010/api/ai/help)
case "$code" in 401|400) ok "AI service /api/ai/help (answered $code, as expected without a login)";; *) bad "AI service ($code)";; esac
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{}' http://$LISTEN_IP:8687/ai/help)
case "$code" in 401|400) ok "App proxy /ai/ reaches the AI service ($code)";; *) bad "App proxy /ai/ ($code) - are tbrun and tbhelpapp both on network tbnet?";; esac
code=$(curl -s -o /dev/null -w '%{http_code}' http://$LISTEN_IP:3020/health); [ "$code" = 200 ] && ok "Activity logging /health" || bad "Activity logging /health ($code)"
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{}' http://$LISTEN_IP:8687/ev/)
case "$code" in 202) ok "App proxy /ev/ reaches activity logging (202)";; 404) printf '  \033[33m--\033[0m    %s\n' "App proxy /ev/ not in this tbrun image yet (activity events from tbrun are off)";; *) bad "App proxy /ev/ ($code) - are tbrun and tbactivity both on network tbnet?";; esac
curl -fsS http://$LISTEN_IP:8687/sw.js 2>/dev/null | head -1 | grep -q TB-OFFLINE-SW && ok "App + offline worker" || bad "App sw.js"
curl -fsS http://$LISTEN_IP:8687/runtime-config.json >/dev/null 2>&1 && ok "runtime-config.json served" || bad "runtime-config.json"
if [ -n "$BLOG" ]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' http://$LISTEN_IP:1339/_health); [ "$code" = 204 ] && ok "Blog Strapi /_health" || bad "Blog Strapi /_health ($code)"
  code=$(curl -s -o /dev/null -w '%{http_code}' http://$LISTEN_IP:3011/);        [ "$code" = 200 ] && ok "Blog home page" || bad "Blog home page ($code)"
fi
if [ -n "$TREND" ]; then   # bound to this server only (never LISTEN_IP): no proxy route
  code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:1340/_health); [ "$code" = 204 ] && ok "Trend Strapi /_health" || bad "Trend Strapi /_health ($code)"
  docker exec tbhelpapp node -e "fetch('http://tbtrend-strapi:1340/_health').then(r=>process.exit(r.status<400?0:1),()=>process.exit(1))" 2>/dev/null \
    && ok "Timebars Cloud reaches the trend Strapi over tbnet" || bad "Timebars Cloud cannot reach http://tbtrend-strapi:1340 - are both on network tbnet?"
  grep -q '^TREND_STRAPI_TOKEN=.\+' "$ROOT/secrets.env" 2>/dev/null && ok "TREND_STRAPI_TOKEN set" \
    || bad "TREND_STRAPI_TOKEN empty in secrets.env - DEPLOY.md, Project trends"
fi
echo "Machine:"
df -h / | awk 'NR==2 {print "  disk used " $5 " of " $2}'
free -h | awk '/Mem:/ {print "  memory used " $3 " of " $2}'
exit $FAIL
