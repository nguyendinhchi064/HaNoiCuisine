"""Operational endpoints used by Docker health checks and the release scripts."""
from fastapi.testclient import TestClient

from app.main import app

# Not used as a context manager: the lifespan (create_all) does not run,
# so no database is needed.
client = TestClient(app)


def test_healthz_is_liveness_only():
    r = client.get("/healthz")
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}


def test_readyz_reports_503_when_dependencies_are_down():
    r = client.get("/readyz")
    assert r.status_code == 503
    body = r.json()
    assert body["status"] == "not-ready"
    assert body["checks"] == {"database": "unavailable", "redis": "unavailable"}


def test_version_exposes_build_identity(monkeypatch):
    r = client.get("/version")
    assert r.status_code == 200
    assert set(r.json()) == {"service", "version", "git_sha"}
