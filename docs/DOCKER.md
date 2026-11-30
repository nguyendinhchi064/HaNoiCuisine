# Docker design decisions — HaNoiCuisine

Each decision maps a lab of the ESILV *Docker DevOps Foundations* course to a
concrete problem found in this project before the `docker-hardening` branch.
Compare with `git diff main..docker-hardening`.

## What the project looked like before

| Area | Before | Risk |
|---|---|---|
| Ports | `db 5432`, `redis 6379`, `api 8000` published on **0.0.0.0** | anyone on the same Wi-Fi reaches the database and a password-less Redis |
| Secrets | `POSTGRES_PASSWORD: secret` in compose; `JWT_SECRET=eng`; `ADMIN_SECRET` hard-coded default; `dev-secret-change-me` fallback | forged JWTs and admin sessions, trivial DB login |
| Image | `python:3.11-slim` tag, single stage, gcc + libpq-dev, root, `uvicorn --reload`, `COPY . .`, **no .dockerignore** | `.env` baked into the image, compiler in production, dev server |
| Dependencies | `requirements.txt` in UTF-16, no hashes, pytest/ruff in runtime, `requests` unpinned | non-reproducible build, supply-chain substitution |
| Runtime | `./:/app` bind mount, one flat network, no limits | container runs laptop code, not the scanned image |
| Database | `002_indexes.sql` indexes a table that does not exist yet, then `DROP TABLE places` | first start on an empty volume fails |
| CI | two duplicated workflows, unpinned actions, only `compileall`; `test_predictor.py` imports deleted ML code | no real gate; red test suite |

## TD1 — images vs containers, immutable references

* **Every image is referenced by digest** (`versions.env`): Python, nginx and
  Trivy reuse the course-approved digests; PostGIS and Redis are resolved once
  by `scripts/pin-images.sh`. *Why:* a tag such as `postgis/postgis:16-3.4`
  is rebuilt upstream; a digest guarantees that what I tested is what runs.
* Compose refuses to start while a digest is missing (`${POSTGIS_IMAGE:?}`).

## TD2 — a production image

* **Multi-stage build**: the builder installs a hash-locked venv
  (`--require-hashes --only-binary=:all:`); the runtime stage copies only the
  venv and `app/`. *Why:* no compiler, no pip cache, smaller attack surface.
* **Allowlist `.dockerignore`** (`*` then `!app/`, `!requirements.lock`).
  *Why:* the old `COPY . .` copied `.env` with every secret into the image.
* **Non-root `USER 10001:10001`**, code owned by root (the process cannot
  rewrite itself), **no `--reload`**, exec-form `CMD`, `HEALTHCHECK` on
  `/healthz`, OCI labels + `/version` with the same Git SHA.
* **One dependency source** (`pyproject.toml`) → `requirements.lock`
  (runtime) and `requirements-dev.lock` (CI), UTF-8, every package hashed.

## TD3 — networks, secrets, data

* **Secrets in Docker-owned volumes**, generated inside a `--network none`
  container by `scripts/bootstrap.sh`: never on the host disk, never printed,
  never regenerated (PostgreSQL keeps its initial password).
* Files are `0440`, group `20001`; the API joins that group with `group_add`.
  **Three secret volumes** so each service sees only its own secrets:
  Redis never sees the DB password, PostgreSQL never sees the JWT key.
* The app reads `*_FILE` (`app/settings.py`) and **fails closed**: no default
  secret, minimum 32 characters for the JWT and admin keys.
* **Redis requires a password** through an ACL file that stores only a
  SHA-256 of it (not visible in `ps` or `docker inspect`).
* **External volume** `hanoicuisine_pgdata`: survives `docker compose down -v`.
* **Backup + restore proof**: `pg_dump -Fc` validated with `pg_restore --list`
  and a SHA-256; `restore-test.sh` restores into a disposable PostGIS
  container with `--network none` and a tmpfs, from `template0`, and counts rows.

## TD4 — a multi-service Compose application

* **nginx is the only entry point**, on `127.0.0.1:8088` only.
* **Two networks**: `edge` (proxy ↔ API, and the API's way to the Internet)
  and `data` (`internal: true`: API ↔ PostgreSQL/Redis). *Why two and not
  one:* the API must call OpenWeather and Nominatim, the database must not
  reach anything; the proxy cannot even resolve `db`.
* **Health-gated start**: db (`pg_isready` over TCP, so the temporary init
  server does not count) and redis healthy → API `/readyz` healthy → proxy.
* nginx resolves the API name at request time (`resolver 127.0.0.11` + a
  variable in `proxy_pass`), so recreating the API never leaves a stale IP.
  `Host $http_host` keeps the port so SQLAdmin builds correct URLs.

## TD5 — least privilege and scanning

* proxy, api, redis: `read_only`, tmpfs `/tmp`, `cap_drop: ALL`,
  `no-new-privileges`, non-root, memory/CPU/PID limits.
* **Documented exception — PostgreSQL**: the entrypoint must start as root to
  fix ownership, then drops to UID 999; it keeps only CHOWN, DAC_OVERRIDE,
  FOWNER, SETGID, SETUID.
* Dependency upgrades with known CVE fixes: `python-jose 3.3.0 → 3.4.0`,
  `python-multipart 0.0.9 → 0.0.20`, `requests` pinned to 2.32.4.
* Trivy SBOM (CycloneDX) + filtered scan in CI on the exact digest.
* `scripts/verify.sh` checks every claim on the LIVE containers (ports, UID,
  capabilities, read-only FS, network isolation, secret visibility, NOAUTH).

## TD6 — CI/CD and release

* One workflow, actions **pinned by commit SHA**, `contents: read` by default;
  only the publish job gets `packages: write`.
* **Policy as code** (`scripts/check_definitions.py`) rejects the old
  project's mistakes (0.0.0.0 ports, `--reload`, clear passwords, `./:/app`,
  mutable tags, no `.dockerignore` …); a **self-test** re-introduces 32
  violations one by one and fails if any is not rejected.
* Push to `main` → one image tagged with the Git SHA → SBOM + scan of that
  digest → checksummed `release` artifact. Nothing deploys automatically.
* `scripts/deploy.sh` accepts **only an immutable GHCR digest**, verifies the
  runtime contract, records current/previous atomically under a lock and
  **rolls back automatically** if verification fails.

## Trade-offs I accepted

* One uvicorn worker: the lifespan runs `create_all` once; a migration tool
  (Alembic) would be the next step before scaling to several workers.
* `--forwarded-allow-ips "*"`: acceptable because only the proxy shares the
  API's networks; nothing else can reach port 8000.
* The API stays on `edge` for outbound HTTP; a separate egress proxy would be
  stricter but is out of scope for a student project.
* Application-level gaps outside the Docker scope (kept as known issues):
  place create/update/delete routes do not require authentication.
