"""Put a believable day of data into an empty database.

Run as a Job, never automatically, and never against production. There is a
guard, and the guard is the only thing standing between a convenience script and
somebody's real customer list.

    python -m shiftpilot.seed

Prints the tenant id and the staff numbers, which are what the load generator and
any manual testing need.
"""

from __future__ import annotations

import asyncio
import sys
import uuid
from datetime import UTC, datetime, timedelta

from sqlalchemy import select

from shiftpilot.config import get_settings
from shiftpilot.db import SessionFactory, engine
from shiftpilot.models import Employee, Shift, Tenant
from shiftpilot.security import hash_pin

DEMO_TENANT_NAME = "Northgate Retail Group"
DEMO_PIN = "4821"

STAFF = [
    ("0001", "Ama Boateng", "Northgate Mall", 0),
    ("0002", "Dev Patel", "Northgate Mall", 0),
    ("0003", "Rosa Mendes", "Northgate Mall", 15),
    ("0004", "Liam Novak", "Northgate Mall", 15),
    ("0005", "Fatima Haddad", "Riverside Store", 0),
    ("0006", "Tomas Virtanen", "Riverside Store", 30),
]


async def seed() -> None:
    settings = get_settings()
    if settings.environment.lower() == "production":
        print("refusing to seed a production database", file=sys.stderr)
        raise SystemExit(2)

    async with SessionFactory() as session:
        existing = await session.execute(
            select(Tenant).where(Tenant.name == DEMO_TENANT_NAME)
        )
        tenant = existing.scalar_one_or_none()

        if tenant is None:
            tenant = Tenant(id=uuid.uuid4(), name=DEMO_TENANT_NAME)
            session.add(tenant)
            await session.flush()

        # Shifts start on the hour, with staggered offsets, so that the manager
        # view has people early, on time, late and missing rather than a single
        # uniform state.
        base = datetime.now(UTC).replace(minute=0, second=0, microsecond=0)

        for staff_number, full_name, location, offset_minutes in STAFF:
            found = await session.execute(
                select(Employee).where(
                    Employee.tenant_id == tenant.id,
                    Employee.staff_number == staff_number,
                )
            )
            employee = found.scalar_one_or_none()

            if employee is None:
                employee = Employee(
                    tenant_id=tenant.id,
                    full_name=full_name,
                    staff_number=staff_number,
                    pin_hash=hash_pin(DEMO_PIN),
                )
                session.add(employee)
                await session.flush()

            start = base + timedelta(minutes=offset_minutes)
            already = await session.execute(
                select(Shift).where(
                    Shift.tenant_id == tenant.id,
                    Shift.employee_id == employee.id,
                    Shift.scheduled_start == start,
                )
            )
            if already.scalar_one_or_none() is None:
                session.add(
                    Shift(
                        tenant_id=tenant.id,
                        employee_id=employee.id,
                        location=location,
                        scheduled_start=start,
                        scheduled_end=start + timedelta(hours=8),
                    )
                )

        await session.commit()

        print(f"tenant_id    {tenant.id}")
        print(f"staff        {', '.join(number for number, *_ in STAFF)}")
        print(f"pin          {DEMO_PIN}")

    await engine.dispose()


if __name__ == "__main__":
    asyncio.run(seed())
