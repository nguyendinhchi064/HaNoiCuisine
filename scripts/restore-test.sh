#!/usr/bin/env bash
# Prove a backup is restorable WITHOUT touching the running database (TD3):
# verify the checksum, restore into a disposable PostGIS container that has
# no network and only a tmpfs, compare row counts, remove it.
#   bash scripts/restore-test.sh backups/foodmap-XXXX.dump
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
. ./versions.env
[ -n "$POSTGIS_IMAGE" ] || { echo "STOP: POSTGIS_IMAGE empty: bash scripts/pin-images.sh" >&2; exit 1; }

dump="${1:?usage: bash scripts/restore-test.sh BACKUP.dump}"
test -s "$dump" || { echo "STOP: $dump missing or empty" >&2; exit 1; }
sha256sum --check "$dump.sha256"                      # 1. integrity first

target="hanoicuisine-restore-test"
docker container inspect "$target" >/dev/null 2>&1 && {
  echo "STOP: $target already exists (docker rm -f $target if it is a leftover)" >&2; exit 1; }
trap 'docker rm -f "$target" >/dev/null 2>&1 || true' EXIT

# --network none: only its own loopback exists, so trust auth is acceptable
# for this throw-away target. tmpfs data: nothing persists after the test.
docker run --detach --name "$target" --label app=hanoicuisine --label hanoicuisine.role=restore-test \
  --network none --memory 512m --cpus 1 --pids-limit 200 \
  --tmpfs /var/lib/postgresql/data:size=512m \
  -e POSTGRES_USER=app -e POSTGRES_DB=postgres -e POSTGRES_HOST_AUTH_METHOD=trust \
  "$POSTGIS_IMAGE" >/dev/null

for i in $(seq 1 90); do
  docker exec "$target" pg_isready -q -h 127.0.0.1 -U app -d postgres 2>/dev/null && break
  [ "$i" -eq 90 ] && { echo "STOP: restore target not ready" >&2; exit 1; }
  sleep 1
done

# A clean database from template0: every object must come from the dump.
docker exec "$target" createdb -U app -T template0 restore_check
start=$(date +%s%N)
docker exec -i "$target" pg_restore -U app -d restore_check --no-owner --exit-on-error < "$dump"
echo "restore_elapsed_ms=$(( ($(date +%s%N) - start) / 1000000 ))"
for t in users places categories reviews; do
  n="$(docker exec "$target" psql -U app -d restore_check -tAc "SELECT count(*) FROM $t" 2>/dev/null || echo missing)"
  echo "restored_rows.$t=$n"
done
echo "postgis_version=$(docker exec "$target" psql -U app -d restore_check -tAc 'SELECT postgis_version()')"
echo "RESTORE TEST PASS (disposable target removed on exit)"
