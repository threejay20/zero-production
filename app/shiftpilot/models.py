"""The ShiftPilot data model.

Five tables. Every one of them carries a tenant_id, because twenty-two customers
share one database and keeping their rows apart is this application's job rather
than the database's.

A note on that, because it is the kind of thing that gets asked about. Shared
tables with a tenant column is the cheapest of the three usual tenancy models and
the easiest to get wrong, since a single query missing its tenant filter shows one
customer another customer's staff. The alternatives, a schema per tenant or a
database per tenant, isolate properly and cost operational effort that grows with
every customer signed. At twenty-two tenants on one small database the column wins.
At several hundred, or the first time a customer demands their data physically
separate, it stops winning, and that is the point to revisit it.
"""

from __future__ import annotations

import uuid
from datetime import datetime

from sqlalchemy import (
    Boolean,
    CheckConstraint,
    DateTime,
    ForeignKey,
    Index,
    Integer,
    String,
    Uuid,
    func,
)
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, relationship


class Base(DeclarativeBase):
    pass


def _uuid() -> uuid.UUID:
    return uuid.uuid4()


class Tenant(Base):
    __tablename__ = "tenants"

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=_uuid)
    name: Mapped[str] = mapped_column(String(200), nullable=False)
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    employees: Mapped[list[Employee]] = relationship(back_populates="tenant")


class Employee(Base):
    __tablename__ = "employees"

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=_uuid)
    tenant_id: Mapped[uuid.UUID] = mapped_column(
        Uuid, ForeignKey("tenants.id", ondelete="CASCADE"), nullable=False
    )

    full_name: Mapped[str] = mapped_column(String(200), nullable=False)

    # The staff number an employee types on the terminal. Unique within a tenant
    # only, because two different customers will both have an employee 0001.
    staff_number: Mapped[str] = mapped_column(String(32), nullable=False)

    # Argon2 hash of the PIN. The PIN itself is never stored and never logged.
    pin_hash: Mapped[str] = mapped_column(String(255), nullable=False)

    is_active: Mapped[bool] = mapped_column(Boolean, nullable=False, default=True)
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    tenant: Mapped[Tenant] = relationship(back_populates="employees")

    __table_args__ = (
        Index("ix_employees_tenant_staff", "tenant_id", "staff_number", unique=True),
    )


class Shift(Base):
    __tablename__ = "shifts"

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=_uuid)
    tenant_id: Mapped[uuid.UUID] = mapped_column(
        Uuid, ForeignKey("tenants.id", ondelete="CASCADE"), nullable=False
    )
    employee_id: Mapped[uuid.UUID] = mapped_column(
        Uuid, ForeignKey("employees.id", ondelete="CASCADE"), nullable=False
    )

    location: Mapped[str] = mapped_column(String(120), nullable=False)
    scheduled_start: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False
    )
    scheduled_end: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False
    )

    __table_args__ = (
        # The manager view asks for one tenant, one location, one day, over and
        # over within the same minute at every shift boundary. This index is the
        # difference between that being cheap and being the reason the database
        # falls over three times a day.
        Index("ix_shifts_tenant_location_start", "tenant_id", "location", "scheduled_start"),
        Index("ix_shifts_tenant_employee_start", "tenant_id", "employee_id", "scheduled_start"),
    )


class ClockEvent(Base):
    __tablename__ = "clock_events"

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=_uuid)
    tenant_id: Mapped[uuid.UUID] = mapped_column(
        Uuid, ForeignKey("tenants.id", ondelete="CASCADE"), nullable=False
    )
    employee_id: Mapped[uuid.UUID] = mapped_column(
        Uuid, ForeignKey("employees.id", ondelete="CASCADE"), nullable=False
    )
    shift_id: Mapped[uuid.UUID | None] = mapped_column(
        Uuid, ForeignKey("shifts.id", ondelete="SET NULL"), nullable=True
    )

    # "in" or "out", held as text with a constraint rather than as a PostgreSQL
    # enum type. Adding a value to a native enum is a schema change with its own
    # locking behaviour, where adding one here is a change to the constraint and
    # nothing else.
    kind: Mapped[str] = mapped_column(String(8), nullable=False)

    happened_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False
    )

    # Where the photo lives in object storage. Written when the event is created,
    # before the photo exists, because the upload link has to name its
    # destination before anything is uploaded to it.
    photo_key: Mapped[str] = mapped_column(String(400), nullable=False)
    photo_confirmed: Mapped[bool] = mapped_column(
        Boolean, nullable=False, default=False
    )

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    __table_args__ = (
        CheckConstraint("kind IN ('in', 'out')", name="ck_clock_events_kind"),
        Index("ix_clock_events_tenant_employee_time", "tenant_id", "employee_id", "happened_at"),
        Index("ix_clock_events_shift", "shift_id"),
    )


class PhotoAnalysis(Base):
    __tablename__ = "photo_analysis"

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=_uuid)
    tenant_id: Mapped[uuid.UUID] = mapped_column(
        Uuid, ForeignKey("tenants.id", ondelete="CASCADE"), nullable=False
    )
    clock_event_id: Mapped[uuid.UUID] = mapped_column(
        Uuid, ForeignKey("clock_events.id", ondelete="CASCADE"), nullable=False
    )

    status: Mapped[str] = mapped_column(String(16), nullable=False, default="pending")
    thumbnail_key: Mapped[str | None] = mapped_column(String(400), nullable=True)

    # A perceptual hash of the photo. Two clock-ins by different staff numbers
    # producing a near identical hash is the signal that one person is clocking
    # in for another, which is the fraud this product exists to stop.
    fingerprint: Mapped[str | None] = mapped_column(String(64), nullable=True)

    failure_reason: Mapped[str | None] = mapped_column(String(400), nullable=True)

    # How many times the worker has picked this message up. A message that keeps
    # failing has to stop being retried at some point, or one poisonous photo
    # occupies a worker for ever.
    attempts: Mapped[int] = mapped_column(Integer, nullable=False, default=0)

    processed_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )

    __table_args__ = (
        CheckConstraint(
            "status IN ('pending', 'done', 'failed')", name="ck_photo_analysis_status"
        ),
        Index("ix_photo_analysis_event", "clock_event_id", unique=True),
        Index("ix_photo_analysis_tenant_fingerprint", "tenant_id", "fingerprint"),
    )
