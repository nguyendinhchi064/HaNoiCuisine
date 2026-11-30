"""Test configuration: safe, obviously fake settings set BEFORE the app imports.

No real database or Redis is needed: they point at closed local ports, which
is exactly what the /readyz "not ready" test relies on.
"""
import os

os.environ.setdefault("DATABASE_URL", "postgresql+psycopg://test:test@127.0.0.1:1/test")
os.environ.setdefault("JWT_SECRET", "test-only-jwt-secret-0123456789abcdef")
os.environ.setdefault("ADMIN_SECRET", "test-only-admin-secret-0123456789abcdef")
os.environ.setdefault("REDIS_HOST", "127.0.0.1")
os.environ.setdefault("REDIS_PORT", "1")
