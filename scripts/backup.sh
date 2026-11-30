#!/usr/bin/env bash
# Bounded, validated PostGIS backup with a SHA-256 checksum (TD3).
#   bash scripts/backup.sh [OUTPUT.dump]     default: backups/foodmap-<UTC>.dump
# backups/ is git-ignored and created 0700 (a dump contains user data and
# password hashes).
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

out="${1:-backups/foodmap-$(date -u +%Y%m%dT%H%M%SZ).dump}"
umask 077
mkdir -p "$(dirname "$out")"
chmod 700 "$(dirname "$out")"
git check-ignore -q "$out" || { echo "STOP: $out would not be ignored by Git" >&2; exit 1; }

db="$(bash scripts/compose.sh ps -q db)"
[ -n "$db" ] || { echo "STOP: the db service is not running" >&2; exit 1; }

tmp="$out.partial"
trap 'rm -f -- "$tmp" "$tmp.list"' EXIT
# Unix-socket connection inside the container: no password leaves the volume.
timeout 300 docker exec "$db" pg_dump --username app --dbname foodmap --format custom --no-password > "$tmp"
test -s "$tmp" || { echo "STOP: backup is empty" >&2; exit 1; }
# Validate without restoring: the archive must list the core tables' data.
docker exec -i "$db" pg_restore --list < "$tmp" > "$tmp.list"
for t in places users; do
  grep -q "TABLE DATA public $t " "$tmp.list" || { echo "STOP: archive has no data entry for table $t" >&2; exit 1; }
done
mv -- "$tmp" "$out"; mv -- "$tmp.list" "$out.list"
trap - EXIT
sha256sum "$out" > "$out.sha256"
echo "backup=$out bytes=$(stat -c %s "$out") entries=$(grep -vc '^;' "$out.list")"
cat "$out.sha256"
