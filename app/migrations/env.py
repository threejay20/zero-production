"""Alembic environment.

Runs against a synchronous engine, using the same URL and the same psycopg 3
driver as the application. One driver in the image, two ways of using it.

WHY MIGRATIONS ARE NOT RUN BY THE APPLICATION AT STARTUP.

It is tempting, and it is wrong at more than one replica. Ten API pods starting
together would each try to alter the same table at the same moment. The best case
is nine of them waiting on a lock and failing their startup probe; the worst case
is a partly applied change while traffic is arriving.

So this runs as a Kubernetes Job before the new version rolls out. One pod, one
attempt, and a clear success or failure that the rollout can wait for.
"""

from __future__ import annotations

from logging.config import fileConfig

from alembic import context
from sqlalchemy import engine_from_config, pool

from shiftpilot.config import get_settings
from shiftpilot.models import Base

config = context.config

if config.config_file_name is not None:
    fileConfig(config.config_file_name)

config.set_main_option("sqlalchemy.url", get_settings().database_url)

target_metadata = Base.metadata


def run_migrations_offline() -> None:
    context.configure(
        url=config.get_main_option("sqlalchemy.url"),
        target_metadata=target_metadata,
        literal_binds=True,
        dialect_opts={"paramstyle": "named"},
        compare_type=True,
    )
    with context.begin_transaction():
        context.run_migrations()


def run_migrations_online() -> None:
    connectable = engine_from_config(
        config.get_section(config.config_ini_section, {}),
        prefix="sqlalchemy.",
        poolclass=pool.NullPool,
    )

    with connectable.connect() as connection:
        context.configure(
            connection=connection,
            target_metadata=target_metadata,
            compare_type=True,
        )
        with context.begin_transaction():
            context.run_migrations()


if context.is_offline_mode():
    run_migrations_offline()
else:
    run_migrations_online()
