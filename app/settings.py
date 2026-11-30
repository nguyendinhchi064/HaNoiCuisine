"""Runtime configuration: plain settings from the environment, secrets from files.

Secrets are read from ``<NAME>_FILE`` (a path, e.g. a file in a read-only
Docker volume) so the value never appears in ``docker inspect``, in the
Compose model or in the process environment. ``<NAME>`` itself is accepted as
a fallback for local development outside Docker only.

There are deliberately NO default secret values: a missing or weak secret
stops the API at start-up instead of silently running with "secret" or
"dev-secret-change-me".
"""
from __future__ import annotations

import os
from pathlib import Path
from urllib.parse import quote

APP_VERSION = os.getenv("APP_VERSION", "0.0.0-dev")
GIT_SHA = os.getenv("GIT_SHA", "unknown")


class ConfigError(RuntimeError):
    """Raised when required configuration is missing or unsafe."""


def read_secret(name: str, *, required: bool = True, min_length: int = 0) -> str:
    """Return the secret NAME, preferring the file named by NAME_FILE.

    The value is never included in an error message.
    """
    file_var = f"{name}_FILE"
    path = os.getenv(file_var, "").strip()
    if path:
        try:
            value = Path(path).read_text(encoding="utf-8").strip()
        except OSError as exc:
            raise ConfigError(f"{file_var}={path} cannot be read ({exc.strerror})") from None
    else:
        value = os.getenv(name, "").strip()

    if not value:
        if required:
            raise ConfigError(f"{name} is not set: provide {file_var} (preferred) or {name}")
        return ""
    if len(value) < min_length:
        raise ConfigError(f"{name} is too short: at least {min_length} characters are required")
    return value


def database_url() -> str:
    """SQLAlchemy URL built from DB_* settings and the DB_PASSWORD secret.

    DATABASE_URL is honoured for local development only; the container stack
    never sets it, so the password is not exposed as an environment variable.
    """
    explicit = os.getenv("DATABASE_URL", "").strip()
    if explicit:
        return explicit
    password = read_secret("DB_PASSWORD")
    user = os.getenv("DB_USER", "app")
    host = os.getenv("DB_HOST", "db")
    port = os.getenv("DB_PORT", "5432")
    name = os.getenv("DB_NAME", "foodmap")
    return (
        f"postgresql+psycopg://{quote(user, safe='')}:{quote(password, safe='')}"
        f"@{host}:{port}/{quote(name, safe='')}"
    )
