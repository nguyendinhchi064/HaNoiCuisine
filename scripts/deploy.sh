#!/usr/bin/env bash
# Deploy an APPROVED image digest published by CI, verify it, and roll back
# automatically if the runtime contract fails (TD6, simplified).
#
#   bash scripts/deploy.sh ghcr.io/nguyendinhchi064/hanoicuisine/api@sha256:<64 hex>
#   bash scripts/deploy.sh --rollback        # back to the previous good digest
#
# State (git-ignored): deploy/current and deploy/previous, written atomically.
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
DIGEST_RE='^ghcr\.io/[a-z0-9._/-]+@sha256:[a-f0-9]{64}$'
die() { echo "STOP: $1" >&2; exit "${2:-1}"; }

mkdir -p deploy
exec 9>deploy/.lock
flock -n 9 || die "another deploy or rollback is running"

current="$(cat deploy/current 2>/dev/null || true)"
previous="$(cat deploy/previous 2>/dev/null || true)"
if [ "${1:-}" = --rollback ]; then
  [ -n "$previous" ] || die "no previous release recorded"
  target="$previous"
else
  target="${1:-}"
fi
# Only an immutable GHCR digest is accepted: never a tag, never a local build.
[[ "$target" =~ $DIGEST_RE ]] || die "not an immutable GHCR digest: '$target'" 2

run() { HANOI_API_IMAGE="$1" bash scripts/compose.sh up -d --no-build --wait; }
write_state() {   # atomic: temp file + rename
  printf '%s\n' "$1" > deploy/current.tmp && mv deploy/current.tmp deploy/current
  printf '%s\n' "$2" > deploy/previous.tmp && mv deploy/previous.tmp deploy/previous
}

echo "deploy: $target"
if run "$target" && bash scripts/verify.sh; then
  [ "$target" = "$current" ] || write_state "$target" "$current"
  echo "DEPLOYED: $target (previous: ${current:-none})"
else
  echo "verification FAILED for $target" >&2
  if [ -n "$current" ] && [ "$current" != "$target" ]; then
    echo "automatic rollback to $current" >&2
    run "$current" && bash scripts/verify.sh || die "rollback verification failed: investigate now"
  fi
  exit 1
fi
