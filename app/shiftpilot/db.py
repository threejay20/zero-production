"""Database engine and session handling.

One engine per process, created at import time, with a pool sized by
configuration. Sessions are short lived and scoped to a single request or a
single message.
"""

from collections.abc import AsyncIterator

from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker, create_async_engine

from shiftpilot.config import get_settings

_settings = get_settings()

engine = create_async_engine(
    _settings.database_url,
    pool_size=_settings.database_pool_size,
    max_overflow=_settings.database_max_overflow,
    pool_timeout=_settings.database_pool_timeout_seconds,
    # Hand back a connection that the database closed underneath us rather than
    # failing the request with a confusing error. Costs one round trip when a
    # connection is taken from the pool after sitting idle.
    pool_pre_ping=True,
    echo=False,
)

SessionFactory = async_sessionmaker(
    bind=engine,
    expire_on_commit=False,
    autoflush=False,
)


async def get_session() -> AsyncIterator[AsyncSession]:
    """Yield a session for one unit of work and always close it.

    The commit is left to the caller. A request that fails partway through
    should not have written half of its changes, and the only way to guarantee
    that is for nothing to commit until the whole unit of work has succeeded.
    """
    async with SessionFactory() as session:
        yield session


async def ping() -> None:
    """Prove the database is reachable, for the readiness check.

    Raises if it is not. Deliberately a trivial statement: this answers whether
    a connection can be obtained and a round trip completed, not whether the
    database is healthy in any deeper sense, because a readiness probe that
    tests too much turns someone else's slow query into this pod leaving the
    load balancer.
    """
    from sqlalchemy import text

    async with engine.connect() as connection:
        await connection.execute(text("SELECT 1"))
