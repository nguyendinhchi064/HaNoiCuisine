#!/usr/bin/env bash
# Resolve pyproject.toml into HASH-LOCKED requirement files (TD2).
#   requirements.lock      runtime only  -> copied into the image
#   requirements-dev.lock  runtime + dev -> CI and local tests
# Target = the image: CPython 3.12 on linux/amd64 (manylinux wheels only).
# The old requirements.txt was UTF-16, unhashed, mixed pytest/ruff into the
# runtime and left `requests` unpinned.
#
# Usage (project root, needs Internet):  bash scripts/lock-deps.sh
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
command -v uv >/dev/null || { echo "STOP: uv not found. Install it: python3 -m pip install --user uv" >&2; exit 1; }

common=(--generate-hashes --python-version 3.12 --python-platform x86_64-manylinux_2_28 --only-binary :all:)
uv pip compile pyproject.toml "${common[@]}" --output-file requirements.lock
uv pip compile pyproject.toml --extra dev "${common[@]}" --output-file requirements-dev.lock

for f in requirements.lock requirements-dev.lock; do
  file "$f" | grep -qiE 'ascii|utf-8' || { echo "STOP: $f is not UTF-8/ASCII" >&2; exit 1; }
  echo "$f: $(grep -c '^[a-z0-9]' "$f") packages, $(grep -c -- '--hash=sha256:' "$f") hashes"
done
if grep -qiE '^(pytest|ruff|pyyaml)==' requirements.lock; then
  echo "STOP: a dev tool leaked into the runtime lock" >&2; exit 1
fi
echo "Review and commit: git add requirements.lock requirements-dev.lock"
