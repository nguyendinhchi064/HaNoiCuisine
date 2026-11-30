import pytest

from app.settings import ConfigError, database_url, read_secret


def test_file_secret_is_preferred_and_stripped(tmp_path, monkeypatch):
    f = tmp_path / "jwt"
    f.write_text("from-file-value\n")
    monkeypatch.setenv("DEMO_SECRET_FILE", str(f))
    monkeypatch.setenv("DEMO_SECRET", "from-env-value")
    assert read_secret("DEMO_SECRET") == "from-file-value"


def test_missing_required_secret_fails_closed(monkeypatch):
    monkeypatch.delenv("DEMO_SECRET_FILE", raising=False)
    monkeypatch.delenv("DEMO_SECRET", raising=False)
    with pytest.raises(ConfigError, match="DEMO_SECRET_FILE"):
        read_secret("DEMO_SECRET")


def test_optional_secret_may_be_empty(monkeypatch):
    monkeypatch.delenv("DEMO_SECRET_FILE", raising=False)
    monkeypatch.delenv("DEMO_SECRET", raising=False)
    assert read_secret("DEMO_SECRET", required=False) == ""


def test_short_secret_is_rejected_without_leaking_it(monkeypatch):
    monkeypatch.delenv("DEMO_SECRET_FILE", raising=False)
    monkeypatch.setenv("DEMO_SECRET", "eng")
    with pytest.raises(ConfigError) as exc:
        read_secret("DEMO_SECRET", min_length=32)
    assert "eng" not in str(exc.value)


def test_unreadable_secret_file_fails(tmp_path, monkeypatch):
    monkeypatch.setenv("DEMO_SECRET_FILE", str(tmp_path / "missing"))
    with pytest.raises(ConfigError, match="cannot be read"):
        read_secret("DEMO_SECRET")


def test_database_url_built_from_password_file(tmp_path, monkeypatch):
    f = tmp_path / "db_password"
    f.write_text("p@ss/word:with#chars\n")
    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.setenv("DB_PASSWORD_FILE", str(f))
    monkeypatch.setenv("DB_HOST", "db")
    url = database_url()
    assert url == "postgresql+psycopg://app:p%40ss%2Fword%3Awith%23chars@db:5432/foodmap"
