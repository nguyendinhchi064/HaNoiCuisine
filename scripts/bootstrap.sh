#!/usr/bin/env bash
# Prepare the EXTERNAL volumes and the secrets of the HaNoiCuisine stack (TD3).
#
#   hanoicuisine_pgdata        PostgreSQL/PostGIS data (survives containers)
#   hanoicuisine_db-secret     db_password                         -> db, api
#   hanoicuisine_app-secret    jwt_secret, admin_secret,
#                              redis_password, openweather_api_key -> api only
#   hanoicuisine_redis-secret  users.acl (SHA-256 of redis pw)     -> redis only
#
# * Secrets are generated INSIDE a throw-away container (--network none) and
#   written straight into Docker-owned volumes: no copy on the host disk, no
#   value ever printed, nothing in .env or in compose.yaml.
# * Files are mode 0440, group 20001; owner = the consumer's UID when it is
#   not the API (postgres 999, redis 999). The API reads via group 20001.
# * Idempotent. An existing secret is NEVER regenerated: PostgreSQL keeps the
#   password it was initialised with (TD3 lesson).
#
# Usage (project root):
#   bash scripts/bootstrap.sh                    # create what is missing
#   bash scripts/bootstrap.sh --openweather-key  # (re)enter the OpenWeather key
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
. ./versions.env

LABEL_APP=hanoicuisine
SECRET_GROUP=20001
HELPER=(docker run --rm --network none --user 0:0 --cap-drop ALL --cap-add CHOWN)

die() { echo "STOP: $1" >&2; exit 1; }

# Reuse a volume only if it carries app=hanoicuisine; never touch foreign ones.
ensure_volume() {   # ensure_volume NAME ROLE
  local name="$1" role="$2" owner
  if docker volume inspect "$name" >/dev/null 2>&1; then
    owner="$(docker volume inspect --format '{{index .Labels "app"}}' "$name")"
    [ "$owner" = "$LABEL_APP" ] || die "volume $name exists but is not labelled app=$LABEL_APP; inspect it, do not reuse it blindly"
    echo "reuse:   volume $name"
  else
    docker volume create --label "app=$LABEL_APP" --label "hanoicuisine.role=$role" "$name" >/dev/null
    echo "created: volume $name"
  fi
}

ensure_volume hanoicuisine_pgdata data
ensure_volume hanoicuisine_db-secret secret
ensure_volume hanoicuisine_app-secret secret
ensure_volume hanoicuisine_redis-secret secret

SECRET_MOUNTS=(
  --mount type=volume,source=hanoicuisine_db-secret,target=/s/db
  --mount type=volume,source=hanoicuisine_app-secret,target=/s/app
  --mount type=volume,source=hanoicuisine_redis-secret,target=/s/redis
)

# Generate only what is missing. Values stay inside the container.
"${HELPER[@]}" "${SECRET_MOUNTS[@]}" "$PYTHON_IMAGE" python -c '
import hashlib, os, secrets
GROUP = int(os.environ.get("SECRET_GROUP", "20001"))

def create(path, value, uid):
    if os.path.exists(path):
        print(f"keep:    {path} (existing secret is never regenerated)")
        return
    tmp = path + ".tmp"
    if os.path.exists(tmp):
        os.remove(tmp)
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o400)
    with os.fdopen(fd, "w") as f:
        f.write(value)
    os.chmod(tmp, 0o440)
    os.chown(tmp, uid, GROUP)
    os.rename(tmp, path)
    print(f"created: {path} owner={uid}:{GROUP} mode=0440")

for d in ("/s/db", "/s/app", "/s/redis"):
    os.chown(d, 0, 0)
    os.chmod(d, 0o755)

create("/s/db/db_password", secrets.token_urlsafe(32), 999)        # postgres
create("/s/app/jwt_secret", secrets.token_urlsafe(48), 0)
create("/s/app/admin_secret", secrets.token_urlsafe(48), 0)
create("/s/app/redis_password", secrets.token_urlsafe(32), 0)
create("/s/app/openweather_api_key", "", 0)                          # filled below
if not os.path.exists("/s/redis/users.acl"):
    with open("/s/app/redis_password") as f:
        digest = hashlib.sha256(f.read().strip().encode()).hexdigest()
    create("/s/redis/users.acl", f"user default on #{digest} ~* &* +@all\n", 999)  # redis
else:
    print("keep:    /s/redis/users.acl")
'

# OpenWeather key: typed by me (hidden), streamed through stdin, never echoed.
key_present=0
"${HELPER[@]}" "${SECRET_MOUNTS[@]}" "$PYTHON_IMAGE" test -s /s/app/openweather_api_key && key_present=1
if [ "${1:-}" = --openweather-key ] || { [ "$key_present" -eq 0 ] && [ -t 0 ]; }; then
  read -rsp "OpenWeather API key (Enter to skip; /weather/today then answers 503): " ow_key; echo
  if [ -n "$ow_key" ]; then
    printf '%s' "$ow_key" | "${HELPER[@]}" -i "${SECRET_MOUNTS[@]}" "$PYTHON_IMAGE" python -c '
import os, sys
p = "/s/app/openweather_api_key"; t = p + ".tmp"
v = sys.stdin.read().strip()
if os.path.exists(t): os.remove(t)
fd = os.open(t, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o400)
with os.fdopen(fd, "w") as f: f.write(v)
os.chmod(t, 0o440); os.chown(t, 0, 20001); os.rename(t, p)
print("stored:  /s/app/openweather_api_key (value not shown)")
'
  fi
  unset ow_key
elif [ "$key_present" -eq 0 ]; then
  echo "note:    no OpenWeather key yet; run: bash scripts/bootstrap.sh --openweather-key"
fi

# Metadata only (owner, group, mode, size) - never the values.
"${HELPER[@]}" "${SECRET_MOUNTS[@]}" "$PYTHON_IMAGE" \
  sh -c 'stat -c "secret=%n owner=%u:%g mode=%a bytes=%s" /s/db/* /s/app/* /s/redis/*'

# Who can read what: real consumers + negative controls.
can_read() {   # can_read VOLUME FILE docker-run-args...
  local vol="$1" file="$2"; shift 2
  docker run --rm --network none "$@" --mount "type=volume,source=$vol,target=/s,readonly" \
    "$PYTHON_IMAGE" test -r "/s/$file"
}
check() {   # check EXPECT(yes|no) LABEL VOLUME FILE args...
  local expect="$1" label="$2"; shift 2
  if can_read "$@"; then got=yes; else got=no; fi
  if [ "$got" = "$expect" ]; then echo "PASS: $label"; else echo "FAIL: $label (expected $expect, got $got)"; exit 1; fi
}
check yes "postgres (uid 999) reads db_password"               hanoicuisine_db-secret db_password --user 999:999
check yes "api (uid 10001 + group $SECRET_GROUP) reads db_password" hanoicuisine_db-secret db_password --user 10001:10001 --group-add "$SECRET_GROUP"
check yes "api reads jwt_secret"                                hanoicuisine_app-secret jwt_secret --user 10001:10001 --group-add "$SECRET_GROUP"
check yes "redis (uid 999) reads users.acl"                     hanoicuisine_redis-secret users.acl --user 999:1000
check no  "uid 10001 WITHOUT group $SECRET_GROUP is denied"     hanoicuisine_app-secret jwt_secret --user 10001:10001
check no  "uid 999 (postgres/redis) cannot read app secrets"    hanoicuisine_app-secret jwt_secret --user 999:999
echo "bootstrap complete"
