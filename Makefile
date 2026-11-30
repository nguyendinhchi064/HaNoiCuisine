# HaNoiCuisine - Docker runbook shortcuts. Every target calls a script in scripts/.
SHELL := /bin/bash
DUMP ?=

.PHONY: help lock pin bootstrap up seed verify ps logs down backup restore-test test policy clean

help:
	@echo "First time:  make lock pin bootstrap up seed verify"
	@echo "Daily:       make up | ps | logs | down"
	@echo "Data:        make backup ; make restore-test DUMP=backups/<file>.dump"
	@echo "Checks:      make test policy verify"

lock:          ## hash-locked requirements from pyproject.toml (needs uv + Internet)
	bash scripts/lock-deps.sh
pin:           ## resolve PostGIS/Redis tags to digests in versions.env
	bash scripts/pin-images.sh
bootstrap:     ## external volumes + secrets (never regenerated)
	bash scripts/bootstrap.sh
up:            ## build the API locally and start the stack, wait for health
	GIT_SHA=$$(git rev-parse HEAD) bash scripts/compose.sh up -d --build --wait
seed:          ## load the 10 sample Hanoi places
	bash scripts/seed-places.sh
verify:        ## runtime contract + HTTP smoke + persistence across recreation
	bash scripts/verify.sh --persistence
ps:
	bash scripts/compose.sh ps
logs:
	bash scripts/compose.sh logs --tail=100 -f
down:          ## stop and remove containers (external volumes keep the data)
	bash scripts/compose.sh down
backup:
	bash scripts/backup.sh
restore-test:
	bash scripts/restore-test.sh $(DUMP)
test:          ## unit tests in a local venv from the hash-locked dev requirements
	python3 -m venv .venv-test
	.venv-test/bin/pip install --quiet --require-hashes --only-binary=:all: -r requirements-dev.lock
	.venv-test/bin/python -m pytest -q
policy:        ## same policy check + self-test as CI
	set -a; . ./versions.env; set +a; \
	HANOI_API_IMAGE="ghcr.io/placeholder/hanoicuisine/api@sha256:$$(printf "0%.0s" {1..64})" \
	  docker compose config --format json > /tmp/hanoi-model.json; \
	python3 scripts/check_definitions.py /tmp/hanoi-model.json Dockerfile .dockerignore; \
	python3 scripts/check_definitions.py --self-test /tmp/hanoi-model.json Dockerfile .dockerignore
clean:
	find . -name '__pycache__' -prune -exec rm -rf {} +
	rm -rf .pytest_cache .venv-test build dist *.egg-info
