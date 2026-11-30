#!/usr/bin/env bash
# Load the 10 sample Hanoi places (places_seed_utf8.csv) into the running
# database, approved and public, with a weather score for every bucket so
# /weather/today and /places/map return data. Idempotent (by place name).
# Run after the API has started once (it creates the tables).
#   bash scripts/seed-places.sh
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
db="$(bash scripts/compose.sh ps -q db)"
[ -n "$db" ] || { echo "STOP: db is not running" >&2; exit 1; }

docker exec -i "$db" psql -v ON_ERROR_STOP=1 -U app -d foodmap -q \
  -c "CREATE TEMP TABLE seed(name text, address text, ward text, district text, city text, phone text, website text, price_level smallint, rating numeric, lat float8, lon float8)" \
  -c "\copy seed FROM pstdin WITH (FORMAT csv, HEADER true)" \
  -c "INSERT INTO places (name, address, ward, district, city, phone, website, price_level, rating, geom, is_public, status, published_at)
      SELECT s.name, s.address, s.ward, s.district, s.city, NULLIF(trim(s.phone), ''), NULLIF(trim(s.website), ''),
             s.price_level, s.rating, ST_SetSRID(ST_MakePoint(s.lon, s.lat), 4326)::geography, true, 'approved', now()
      FROM seed s WHERE NOT EXISTS (SELECT 1 FROM places p WHERE p.name = s.name)" \
  -c "INSERT INTO place_weather_score (place_id, weather_bucket, score)
      SELECT p.id, b, round(p.rating / 5.0, 2) FROM places p JOIN seed s ON s.name = p.name
      CROSS JOIN unnest(ARRAY['hot','warm','cool','cold','rain']) AS b
      ON CONFLICT DO NOTHING" \
  -c "SELECT 'places=' || count(*) FROM places" < places_seed_utf8.csv
