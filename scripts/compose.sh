#!/usr/bin/env bash
# Run `docker compose` with the pinned image references from versions.env.
#   bash scripts/compose.sh up -d --build
#   bash scripts/compose.sh ps
# Release mode (TD6): run an image published by CI, by digest, never building:
#   HANOI_API_IMAGE=ghcr.io/nguyendinhchi064/hanoicuisine/api@sha256:... \
#     bash scripts/compose.sh up -d --no-build
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
set -a
. ./versions.env
set +a
exec docker compose "$@"
