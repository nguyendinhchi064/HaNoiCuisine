#!/usr/bin/env bash
# Resolve the PostGIS and Redis tags to immutable digests ONCE and record them
# in versions.env (TD1: a tag can move, a digest cannot). Run it on a machine
# with Internet access, review `git diff versions.env`, then commit.
#
# Usage (project root):  bash scripts/pin-images.sh            # PostGIS + Redis
#                        bash scripts/pin-images.sh --python   # also refresh the Python base
# --python replaces the course-approved Python digest with the current one
# (security fixes in Debian packages, see docs/TRIAGE.md) in versions.env AND
# in the Dockerfile default, so CI and local builds stay identical.
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
. ./versions.env

pin() {   # pin VAR TAG
  local var="$1" tag="$2" repo_digest
  docker pull --quiet --platform "$COURSE_IMAGE_PLATFORM" "$tag" >/dev/null
  repo_digest="$(docker image inspect --format '{{index .RepoDigests 0}}' "$tag")"
  case "$repo_digest" in *@sha256:*) ;; *) echo "STOP: no registry digest for $tag" >&2; exit 1;; esac
  local pinned="${tag}@${repo_digest#*@}"
  sed -i "s|^export ${var}=.*|export ${var}='${pinned}'|" versions.env
  echo "${var}=${pinned}"
}

pin POSTGIS_IMAGE "$POSTGIS_TAG"
if [ "${1:-}" = --python ]; then
  pin PYTHON_IMAGE "$PYTHON_TAG"
  . ./versions.env
  sed -i "s|^ARG PYTHON_IMAGE=.*|ARG PYTHON_IMAGE=${PYTHON_IMAGE}|" Dockerfile
  sed -i "s|^# Same value as PYTHON_IMAGE in versions.env (course-approved digest).|# Same value as PYTHON_IMAGE in versions.env (refreshed for security fixes).|" Dockerfile
  grep -n "^ARG PYTHON_IMAGE=" Dockerfile
fi
pin REDIS_IMAGE "$REDIS_TAG"
sed -i "s|^export PINNED_AT_UTC=.*|export PINNED_AT_UTC='$(date -u +%FT%TZ)'|" versions.env
echo "Review: git diff versions.env   then commit it."
