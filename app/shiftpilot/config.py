"""Configuration for every ShiftPilot process.

Everything arrives from the environment. Nothing is read from a file on disk,
and no setting that differs between environments carries a default, so a missing
value fails at startup with a message naming it rather than halfway through a
request at the worst possible moment.

The settings that carry defaults are the ones where a wrong value is merely
suboptimal. The settings without defaults are the ones where a wrong value is a
security or correctness problem, which is why they must be stated.
"""

from functools import lru_cache

from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_prefix="SHIFTPILOT_",
        case_sensitive=False,
        extra="ignore",
    )

    environment: str = "development"
    log_level: str = "INFO"

    # PostgreSQL, as a SQLAlchemy URL using the psycopg 3 driver, for example
    # postgresql+psycopg://shiftpilot:...@postgres.shiftpilot.svc:5432/shiftpilot
    database_url: str

    # CONNECTION POOLS ARE A SHARED, FIXED RESOURCE AND THIS IS WHERE REPLICAS
    # STOP BEING FREE.
    #
    # Every API pod opens its own pool. PostgreSQL's own max_connections is the
    # ceiling across all of them, so pool size multiplied by replica count has to
    # stay under it with room to spare for the migration job and for a human with
    # psql during an incident.
    #
    # max_overflow is zero on purpose. The default lets a pool quietly grow past
    # its stated size under load, which means the setting above stops being a
    # limit exactly when a limit would have been useful.
    database_pool_size: int = 5
    database_max_overflow: int = 0
    database_pool_timeout_seconds: int = 5

    # amqp://user:password@rabbitmq.shiftpilot.svc:5672/
    rabbitmq_url: str
    photo_queue_name: str = "shiftpilot.photo.analyse"

    # S3 compatible storage. In the pre-production cluster this points at MinIO.
    # In production it is left unset so boto3 resolves the real AWS endpoint.
    s3_endpoint_url: str | None = None
    s3_region: str = "us-east-1"
    s3_bucket: str
    s3_access_key_id: str
    s3_secret_access_key: str

    # MinIO is reached by a service name with no DNS style bucket hosting, so
    # paths rather than subdomains. Real S3 prefers the opposite and will work
    # either way.
    s3_force_path_style: bool = True

    # The key the API signs its own tokens with. Supplied from a Secret. There is
    # no default, because a default would ship a signing key in the image and
    # every deployment in the world would share it.
    token_signing_key: str
    token_ttl_seconds: int = 60 * 60 * 12

    # How long an upload link stays valid. Short, because it grants write access
    # to a bucket and it only has to survive one photo upload from a phone.
    photo_upload_ttl_seconds: int = 300

    # Shift lateness threshold, in minutes, for the manager view.
    late_after_minutes: int = 5

    # Worker tuning. One message at a time keeps memory predictable, which is the
    # scarce resource on these nodes. Raise it only with a measurement.
    worker_prefetch: int = Field(default=1, ge=1, le=64)
    thumbnail_max_pixels: int = 256


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    """Read the environment once per process.

    Cached because configuration cannot change while a process is running. A pod
    is replaced to change its configuration, which is also what makes a rollback
    mean something.
    """
    return Settings()
