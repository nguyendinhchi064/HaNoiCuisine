from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.settings import database_url

# No default URL with a hard-coded password: settings.database_url() builds it
# from DB_* variables and the DB_PASSWORD_FILE secret, or fails loudly.
# connect_timeout keeps /readyz and start-up bounded when PostgreSQL is down.
engine = create_engine(
    database_url(),
    pool_pre_ping=True,
    connect_args={"connect_timeout": 3},
)
SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
