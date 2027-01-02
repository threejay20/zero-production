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

    # S3 compatible storage. In the pre-production cluster this points at Garage,
    # at http://garage.garage.svc.cluster.local:3900. In production it is left
    # unset so boto3 resolves the real AWS endpoint.
    #
    # Changed from MinIO on 2027-01-02: MinIO's open source edition was archived
    # in February 2026 and has had no security patches since. ADR-0033.
    s3_endpoint_url: str | None = None

    # NO DEFAULT, AND THAT IS THE POINT.
    #
    # This differs per environment, which by this file's own rule means it must
    # be stated. It used to default to us-east-1, which is wrong in every
    # environment this platform has: Garage signs against the region named in
    # its own settings file, and production names a real AWS region.
    #
    # A mismatch here does not produce a message about regions. The signature
    # simply fails to match and the request is rejected, which is an expensive
    # thing to debug from the other end.
    s3_region: str

    s3_bucket: str
    s3_access_key_id: str
    s3_secret_access_key: str

    # Garage is reached by a service name, and bucket-per-subdomain addressing
    # would need a wildcard DNS name and a certificate for every bucket. So
    # paths rather than subdomains. Real S3 prefers the opposite and accepts
    # either.
    s3_force_path_style: bool = True

    # The key the API signs its own tokens with. Supplied from a Secret. There is
    # no default, because a default would ship a signing key in the image and
    # every deployment in the world would share it.
    #
    # THE LENGTH IS ENFORCED HERE BECAUSE NOTHING ELSE ENFORCES IT.
    #
    # PyJWT warns about a key shorter than 32 bytes and then signs with it
    # anyway. A warning in a log nobody reads is not a control, and a short key
    # is the difference between a signature somebody has to steal and one they
    # can work out. Found 2026-12-31, from a warning in the test output.
    #
    # Minimum 32 characters, which for a key generated as ASCII is 32 bytes.
    # Generate one with: python -c "import secrets; print(secrets.token_urlsafe(48))"
    token_signing_key: str = Field(min_length=32)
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

    # TWO LIMITS ON WHAT A WORKER WILL ACCEPT, BOTH ADDED 2026-12-31.
    #
    # An upload link grants write access to one key and says nothing about how
    # many bytes may go there. Without the first limit, anyone holding a link can
    # put a multi-gigabyte file at it and the worker will read the whole thing
    # into memory, on a node with a few hundred megabytes spare.
    #
    # The second is the decompression bomb defence: a small file can describe an
    # enormous picture, and several of the advisories found in the first scan
    # were exactly that. Pillow carries its own default, which is both higher
    # than anything this product needs and invisible until it fires.
    #
    # Eight megabytes and forty million pixels are generous for a photograph
    # taken on a phone, and both are small enough to be survivable.
    max_photo_bytes: int = 8 * 1024 * 1024
    max_image_pixels: int = 40_000_000


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    """Read the environment once per process.

    Cached because configuration cannot change while a process is running. A pod
    is replaced to change its configuration, which is also what makes a rollback
    mean something.
    """
    return Settings()
