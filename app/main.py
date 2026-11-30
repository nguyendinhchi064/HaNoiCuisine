from contextlib import asynccontextmanager

from fastapi import FastAPI, Response
from sqlalchemy import text

from app.api.routes import auth, places, weather
from app.database import engine
from app.models import models
from app.services.admin import init_admin
from app.services.weather import redis_client
from app.settings import APP_VERSION, GIT_SHA


@asynccontextmanager
async def lifespan(app: FastAPI):
    # Single worker in the container, so create_all runs once per start.
    models.Base.metadata.create_all(bind=engine, checkfirst=True)
    yield


app = FastAPI(title="HaNoiCuisine API", version=APP_VERSION, lifespan=lifespan)
app.include_router(auth.router)
app.include_router(places.router)
app.include_router(weather.router)
init_admin(app)


@app.get("/")
def root():
    return {"ok": True}


# ---- Operational endpoints (used by Docker, Compose and the release scripts) ----

@app.get("/healthz", include_in_schema=False)
def healthz():
    """Liveness: the process answers. Never touches PostgreSQL or Redis,
    so a database outage does not make Docker restart a healthy API."""
    return {"status": "ok"}


@app.get("/readyz", include_in_schema=False)
def readyz(response: Response):
    """Readiness: the API can serve real requests (PostgreSQL + Redis reachable).
    Compose uses this to hold the proxy back until the API is usable."""
    checks = {}
    try:
        with engine.connect() as conn:
            conn.execute(text("SELECT 1"))
        checks["database"] = "ok"
    except Exception:  # noqa: BLE001 - report state, never the error details
        checks["database"] = "unavailable"
    try:
        redis_client.ping()
        checks["redis"] = "ok"
    except Exception:  # noqa: BLE001
        checks["redis"] = "unavailable"
    ready = all(v == "ok" for v in checks.values())
    if not ready:
        response.status_code = 503
    return {"status": "ready" if ready else "not-ready", "checks": checks}


@app.get("/version", include_in_schema=False)
def version():
    """Identity of the running build: must match the image's OCI labels."""
    return {"service": "hanoicuisine-api", "version": APP_VERSION, "git_sha": GIT_SHA}
