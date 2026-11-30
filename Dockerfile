# syntax=docker/dockerfile:1.7

# Base image pinned by DIGEST (TD1/TD2): the same bytes on every build.
# Same value as PYTHON_IMAGE in versions.env (refreshed for security fixes).
ARG PYTHON_IMAGE=python:3.12-slim@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016

# ---------------------------------------------------------------------------
# Stage 1 - builder: install ONLY the hash-locked runtime dependencies.
# ---------------------------------------------------------------------------
FROM ${PYTHON_IMAGE} AS builder
ENV PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1 \
    PYTHONDONTWRITEBYTECODE=1
WORKDIR /build
COPY requirements.lock ./

# --require-hashes : refuse any package whose hash is not in the lock file.
# --only-binary    : wheels only, so no gcc / libpq-dev (the old image
#                    installed a compiler it never needed: psycopg is binary).
# Source code is not copied here, so a code change keeps this layer cached.
RUN python -m venv /opt/venv \
 && /opt/venv/bin/python -m pip install \
      --require-hashes --only-binary=:all: --no-compile \
      --requirement requirements.lock

# ---------------------------------------------------------------------------
# Stage 2 - runtime: same pinned base, no build tools, non-root.
# ---------------------------------------------------------------------------
FROM ${PYTHON_IMAGE} AS runtime

ENV PATH="/opt/venv/bin:${PATH}" \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# Fixed numeric identity 10001:10001, no home, no login shell.
RUN groupadd --system --gid 10001 app \
 && useradd --system --uid 10001 --gid 10001 \
      --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin app

WORKDIR /srv

# Only the venv and the application package. Owned by root, so the API
# process (UID 10001) cannot modify its own code. .env, secrets, tests, data
# files and .git never reach the image (allowlist .dockerignore).
COPY --from=builder /opt/venv /opt/venv
COPY app/ ./app/

# Late identity arguments: a new Git SHA only rebuilds these metadata layers.
ARG APP_VERSION=0.0.0-dev
ARG GIT_SHA=unknown
ARG SOURCE_URL=https://github.com/nguyendinhchi064/HaNoiCuisine
LABEL org.opencontainers.image.title="hanoicuisine-api" \
      org.opencontainers.image.description="HaNoiCuisine weather-based food map API" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.source="${SOURCE_URL}"
# /version returns these, so the HTTP answer matches the OCI labels.
ENV APP_VERSION="${APP_VERSION}" \
    GIT_SHA="${GIT_SHA}"

USER 10001:10001
EXPOSE 8000
STOPSIGNAL SIGTERM

# Liveness only (/healthz never touches PostgreSQL or Redis). Python's own
# urllib: no curl in the image.
HEALTHCHECK --interval=15s --timeout=3s --start-period=20s --retries=3 \
  CMD ["python", "-c", "import sys, urllib.request; r = urllib.request.urlopen('http://127.0.0.1:8000/healthz', timeout=2); sys.exit(0 if r.status == 200 else 1)"]

# Exec form: uvicorn is PID 1 and receives SIGTERM directly.
# Production mode: NO --reload (the old image ran the dev auto-reloader).
# --proxy-headers: trust X-Forwarded-* because only the nginx proxy shares the
# API's "edge" network; nothing else can reach port 8000.
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1", "--proxy-headers", "--forwarded-allow-ips", "*", "--no-server-header", "--timeout-graceful-shutdown", "20"]
