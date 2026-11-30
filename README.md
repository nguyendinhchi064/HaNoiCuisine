# HaNoiCuisine

A food map of Hanoi that suggests dishes and nearby places from the current
weather (FastAPI + PostgreSQL/PostGIS + Redis, OpenWeather and Nominatim).

```
browser ──127.0.0.1:8088──▶ proxy (nginx, UID 101)
                              │ edge network
                              ▼
                            api (FastAPI, UID 10001) ──edge──▶ OpenWeather / Nominatim
                              │ data network (internal: no Internet)
                     ┌────────┴────────┐
                     ▼                 ▼
               db (PostGIS)      redis (cache, ACL password)
               external volume   no persistence
```

The container setup applies the ESILV *Docker DevOps Foundations* labs
(TD1–TD6). Why each choice was made: [docs/DOCKER.md](docs/DOCKER.md).

## Run it (Docker)

Requirements: Docker Engine with Compose v2, `uv` (only to regenerate the
dependency locks), Linux/WSL on amd64.

```sh
# one time
bash scripts/lock-deps.sh     # hash-locked requirements (needs Internet)
bash scripts/pin-images.sh    # PostGIS + Redis digests into versions.env
bash scripts/bootstrap.sh     # external volumes + generated secrets (asks for the OpenWeather key)

# start, load sample data, check everything
make up                       # = bash scripts/compose.sh up -d --build --wait
make seed                     # 10 sample places
make verify                   # runtime contract + persistence test
```

Then open <http://127.0.0.1:8088/docs> (API) or <http://127.0.0.1:8088/admin>.

| Task | Command |
|---|---|
| Status / logs | `make ps` / `make logs` |
| Stop (data kept) | `make down` |
| Backup + checksum | `make backup` |
| Prove a backup restores | `make restore-test DUMP=backups/<file>.dump` |
| Unit tests | `make test` |
| Delivery policy (as in CI) | `make policy` |
| Deploy a CI-published digest | `bash scripts/deploy.sh ghcr.io/...@sha256:...` |
| Roll back | `bash scripts/deploy.sh --rollback` |

Always use `scripts/compose.sh` (or `make`) instead of plain `docker compose`:
it loads the pinned image digests from `versions.env`.

## Configuration

Non-secret settings: see `.env.example` (`HANOI_HTTP_PORT`, `GEOCODER_UA`).

Secrets are **never** in `.env`, `compose.yaml` or the image. The API reads
them from files (`*_FILE` variables) mounted read-only from Docker volumes:

| Secret | File | Used by |
|---|---|---|
| Database password | `/run/secrets/db/db_password` | db, api |
| JWT signing key (≥ 32 chars) | `/run/secrets/app/jwt_secret` | api |
| Admin session key (≥ 32 chars) | `/run/secrets/app/admin_secret` | api |
| Redis password | `/run/secrets/app/redis_password` | api |
| OpenWeather API key | `/run/secrets/app/openweather_api_key` | api |
| Redis ACL (SHA-256 of the password) | `/run/secrets/redis/users.acl` | redis |

To change the OpenWeather key: `bash scripts/bootstrap.sh --openweather-key`,
then `bash scripts/compose.sh restart api`.

## Local development without Docker

```sh
python3 -m venv .venv && .venv/bin/pip install --require-hashes -r requirements-dev.lock
export DATABASE_URL=postgresql+psycopg://app:<password>@127.0.0.1:5432/foodmap
export JWT_SECRET=<32+ random chars> ADMIN_SECRET=<32+ random chars>
.venv/bin/uvicorn app.main:app --reload --port 8000
```

`DATABASE_URL` and the plain variables are for local development only; the
container stack uses the `*_FILE` secrets.

## Operational endpoints

| Endpoint | Meaning |
|---|---|
| `GET /healthz` | liveness (process only), used by the image `HEALTHCHECK` |
| `GET /readyz` | readiness: PostgreSQL and Redis reachable (503 otherwise) |
| `GET /version` | version + Git SHA, equal to the image's OCI labels |
