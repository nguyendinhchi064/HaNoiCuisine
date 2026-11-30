#!/usr/bin/env bash
# Runtime contract of the running HaNoiCuisine stack: every claim made in
# compose.yaml is checked against the LIVE containers (TD4 + TD5 style).
# Prints PASS/FAIL per check and exits non-zero if anything fails.
#
#   bash scripts/verify.sh                 # contract + HTTP smoke
#   bash scripts/verify.sh --persistence   # + user survives an API recreation
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

PORT="${HANOI_HTTP_PORT:-8088}"
BASE="http://127.0.0.1:$PORT"
pass=0; fail=0
ok()  { echo "PASS  $1"; pass=$((pass + 1)); }
bad() { echo "FAIL  $1"; fail=$((fail + 1)); }
expect() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }
expect_not() { if eval "$2" >/dev/null 2>&1; then bad "$1"; else ok "$1"; fi; }

cid() { bash scripts/compose.sh ps -q "$1"; }
proxy="$(cid proxy)"; api="$(cid api)"; db="$(cid db)"; redis="$(cid redis)"
for s in proxy api db redis; do
  [ -n "${!s}" ] || { echo "STOP: service $s is not running (bash scripts/compose.sh ps)"; exit 1; }
done

echo "== Publication (only the proxy, only on loopback)"
expect "proxy publishes 127.0.0.1:$PORT" \
  "[ \"\$(docker port $proxy 8080/tcp)\" = '127.0.0.1:$PORT' ]"
for s in api db redis; do
  expect "$s publishes no host port" "[ -z \"\$(docker port ${!s})\" ]"
done

echo "== HTTP through the proxy"
expect "GET /healthz = 200"  "curl -fsS --max-time 5 $BASE/healthz"
expect "GET /readyz  = 200 (database + redis ok)" \
  "curl -fsS --max-time 5 $BASE/readyz | grep -q '\"status\":\"ready\"'"
version_sha="$(curl -fsS --max-time 5 "$BASE/version" | python3 -c 'import json,sys; print(json.load(sys.stdin)["git_sha"])' || true)"
label_sha="$(docker inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$api")"
expect "/version git_sha ($version_sha) = image label revision ($label_sha)" \
  "[ -n '$version_sha' ] && [ '$version_sha' = '$label_sha' ]"
expect "nginx hides its version" "! curl -sSI --max-time 5 $BASE/healthz | grep -qi '^server: nginx/'"
expect "uvicorn server header removed" "! curl -sSI --max-time 5 $BASE/healthz | grep -qi '^server: uvicorn'"

echo "== Hardening (TD5)"
for s in proxy api redis; do
  c="${!s}"
  expect "$s: read-only root filesystem" "[ \"\$(docker inspect --format '{{.HostConfig.ReadonlyRootfs}}' $c)\" = true ]"
  expect "$s: cap_drop ALL" "docker inspect --format '{{json .HostConfig.CapDrop}}' $c | grep -q ALL"
  expect "$s: no-new-privileges" "docker inspect --format '{{json .HostConfig.SecurityOpt}}' $c | grep -q no-new-privileges"
  expect "$s: memory limit set" "[ \"\$(docker inspect --format '{{.HostConfig.Memory}}' $c)\" -gt 0 ]"
done
expect "api runs as uid 10001" "[ \"\$(docker exec $api id -u)\" = 10001 ]"
expect "api PID 1 has no effective capabilities" \
  "docker exec $api grep -q '^CapEff:[[:space:]]*0000000000000000' /proc/1/status"
expect_not "api cannot write its code (/srv/app)" "docker exec $api touch /srv/app/pwned"
expect_not "api cannot write the root filesystem" "docker exec $api touch /pwned"
expect "api can write its tmpfs /tmp" "docker exec $api sh -c 'touch /tmp/ok && rm /tmp/ok'"
# docker top needs a PID column, else it errors (same lesson as TD5).
db_procs="$(docker top "$db" -eo pid,uid,comm 2>&1 | awk 'NR>1 && $3=="postgres" {print $2}')"
expect "db: postgres processes found ($(echo "$db_procs" | grep -c .))" "[ -n \"\$db_procs\" ]"
expect "db: every postgres process runs as uid 999, none as root" \
  "[ -n \"\$db_procs\" ] && echo \"\$db_procs\" | awk '\$1!=999{bad=1} END{exit bad}'"

echo "== Networks (TD4)"
expect "data network is internal" \
  "[ \"\$(docker network inspect --format '{{.Internal}}' hanoicuisine_data)\" = true ]"
expect_not "proxy is not on the data network" \
  "docker inspect --format '{{json .NetworkSettings.Networks}}' $proxy | grep -q hanoicuisine_data"
expect_not "db has no route to the Internet" \
  "docker exec $db timeout 4 bash -c 'exec 3<>/dev/tcp/1.1.1.1/443'"
expect "api can reach OpenWeather (needs edge egress)" \
  "docker exec $api python -c \"import socket; socket.create_connection(('api.openweathermap.org', 443), 4)\""
expect_not "proxy cannot resolve db" "docker exec $proxy nslookup db 127.0.0.11"

echo "== Secrets (TD3)"
expect_not "no secret VALUE in the api environment" \
  "docker inspect --format '{{json .Config.Env}}' $api | grep -Eq '(PASSWORD|SECRET|API_KEY)='"
expect "api env holds *_FILE paths only" \
  "docker inspect --format '{{json .Config.Env}}' $api | grep -q JWT_SECRET_FILE=/run/secrets/app/jwt_secret"
expect_not "redis cannot see app or db secrets" "docker exec $redis ls /run/secrets/app /run/secrets/db"
expect_not "db cannot see app secrets" "docker exec $db ls /run/secrets/app"
expect "redis rejects unauthenticated clients (NOAUTH)" \
  "docker exec $redis redis-cli -h 127.0.0.1 ping 2>&1 | grep -q NOAUTH"
expect_not "no .env or secrets inside the image" "docker exec $api sh -c 'ls -a /srv | grep -Eq \"^\\.env|secrets\"'"

if [ "${1:-}" = --persistence ]; then
  echo "== Persistence: a user survives an API container recreation"
  email="marker-$(date +%s)@example.com"
  pw="marker-$(date +%s%N)"
  body=$(printf '{"name":"marker","email":"%s","password":"%s"}' "$email" "$pw")
  expect "register $email" "curl -fsS --max-time 10 -H 'Content-Type: application/json' -d '$body' $BASE/auth/register"
  old_id="$api"
  bash scripts/compose.sh up -d --no-deps --force-recreate --wait api >/dev/null 2>&1 || true
  new_id="$(cid api)"
  expect "api container was recreated" "[ -n '$new_id' ] && [ '$new_id' != '$old_id' ]"
  login=$(printf '{"email":"%s","password":"%s"}' "$email" "$pw")
  for i in $(seq 1 20); do curl -fsS --max-time 3 "$BASE/readyz" >/dev/null 2>&1 && break; sleep 1; done
  expect "login still works after recreation (data in the external volume)" \
    "curl -fsS --max-time 10 -H 'Content-Type: application/json' -d '$login' $BASE/auth/login-json | grep -q access_token"
fi

echo "== Result: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
