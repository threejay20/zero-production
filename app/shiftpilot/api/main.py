"""The ShiftPilot HTTP API.

ONE UVICORN WORKER PER POD, ALWAYS.

uvicorn can fork several worker processes inside one container. It should not,
here. A pod with four workers has one memory limit covering four processes, so
one greedy request can get all four killed together, and the processor limit is
shared in a way that makes a request slower rather than making the pod report
itself busy. Prometheus also sees four sets of counters behind one address, which
needs a shared directory and gets quietly wrong when a worker restarts.

One process per pod means the pod is the unit of everything: one limit, one set
of metrics, one thing the autoscaler counts. Scale by adding pods.
"""

from __future__ import annotations

import logging
import time
import uuid
from contextlib import asynccontextmanager
from datetime import UTC, datetime, timedelta

from fastapi import FastAPI, HTTPException, Query, Request, status
from fastapi.responses import JSONResponse, PlainTextResponse
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from shiftpilot import db, messaging, observability, storage
from shiftpilot.api.deps import Caller, CallerDep, SessionDep
from shiftpilot.config import get_settings
from shiftpilot.models import ClockEvent, Employee, PhotoAnalysis, Shift
from shiftpilot.observability import log, request_id_var
from shiftpilot.schemas import (
    ClockEventResponse,
    ConfirmResponse,
    HealthResponse,
    ShiftStatus,
    TodayResponse,
    TokenRequest,
    TokenResponse,
)
from shiftpilot.security import issue_token, verify_pin

logger = logging.getLogger("shiftpilot.api")
settings = get_settings()


@asynccontextmanager
async def lifespan(app: FastAPI):
    observability.configure_logging()
    log(logger, logging.INFO, "api starting", environment=settings.environment)

    # The broker connection is NOT opened here on purpose. A process that
    # refuses to start because RabbitMQ is briefly unavailable turns a broker
    # restart into an API outage, when the API can serve the manager view and
    # issue tokens perfectly well without it. The connection is made on first use
    # and reported by the readiness check.
    yield

    await messaging.close()
    await db.engine.dispose()
    log(logger, logging.INFO, "api stopped")


app = FastAPI(
    title="ShiftPilot API",
    version="0.1.0",
    lifespan=lifespan,
    docs_url="/docs" if settings.environment != "production" else None,
    redoc_url=None,
)


@app.middleware("http")
async def context_and_metrics(request: Request, call_next):
    """Give every request an identity, time it, and count it.

    An id supplied by the caller is reused so that a request can be followed
    across services. One is invented when there is none, so there is never a log
    line without one.
    """
    incoming = request.headers.get("x-request-id")
    request_id = incoming if incoming and len(incoming) <= 64 else observability.new_request_id()
    token = request_id_var.set(request_id)

    started = time.perf_counter()
    try:
        response = await call_next(request)
        status_code = response.status_code
    except Exception:
        status_code = 500
        log(
            logger,
            logging.ERROR,
            "request failed",
            path=request.url.path,
            method=request.method,
            exc_info=True,
        )
        raise
    finally:
        elapsed = time.perf_counter() - started

        # The route template, not the path. Counting "/v1/events/{id}/confirm"
        # keeps one series. Counting the real path creates a new series per
        # event id and would eventually exhaust the monitoring stack.
        route = request.scope.get("route")
        route_label = getattr(route, "path", "unmatched")

        observability.http_requests.labels(
            request.method, route_label, str(status_code)
        ).inc()
        observability.http_duration.labels(request.method, route_label).observe(elapsed)
        request_id_var.reset(token)

    response.headers["x-request-id"] = request_id
    return response


# Liveness and readiness are different questions and the difference matters.
#
# Liveness asks whether this process is wedged and should be killed. It touches
# nothing external, because a liveness probe that checks the database restarts
# every API pod the moment the database hiccups, turning a slow query into an
# outage and losing the pods that were about to recover.
#
# Readiness asks whether this process can usefully serve traffic right now. It
# does check dependencies, because a pod that cannot reach the database should
# stop receiving requests without being destroyed.


@app.get("/healthz", response_model=HealthResponse, include_in_schema=False)
async def healthz() -> HealthResponse:
    return HealthResponse(status="alive")


@app.get("/readyz", response_model=HealthResponse, include_in_schema=False)
async def readyz() -> JSONResponse:
    checks: dict[str, str] = {}

    for name, probe in (
        ("database", db.ping),
        ("queue", messaging.ping),
        ("storage", storage.ping),
    ):
        try:
            await probe()
            checks[name] = "ok"
        except Exception as exc:  # noqa: BLE001 - the reason is reported, not raised
            checks[name] = f"failed: {type(exc).__name__}"

    healthy = all(value == "ok" for value in checks.values())
    body = HealthResponse(status="ready" if healthy else "not ready", checks=checks)
    return JSONResponse(
        status_code=status.HTTP_200_OK if healthy else status.HTTP_503_SERVICE_UNAVAILABLE,
        content=body.model_dump(),
    )


@app.get("/metrics", include_in_schema=False)
async def metrics() -> PlainTextResponse:
    return PlainTextResponse(generate_latest(), media_type=CONTENT_TYPE_LATEST)


@app.post("/v1/token", response_model=TokenResponse)
async def create_token(payload: TokenRequest, session: SessionDep) -> TokenResponse:
    result = await session.execute(
        select(Employee).where(
            Employee.tenant_id == payload.tenant_id,
            Employee.staff_number == payload.staff_number,
            Employee.is_active.is_(True),
        )
    )
    employee = result.scalar_one_or_none()

    # The same answer whether the employee does not exist or the PIN is wrong.
    # Two different answers would let anyone enumerate a customer's staff list.
    if employee is None or not verify_pin(employee.pin_hash, payload.pin):
        log(
            logger,
            logging.WARNING,
            "token refused",
            tenant_id=str(payload.tenant_id),
            staff_number=payload.staff_number,
        )
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="staff number or PIN was not accepted",
        )

    token, ttl = issue_token(employee_id=employee.id, tenant_id=employee.tenant_id)
    log(logger, logging.INFO, "token issued", employee_id=str(employee.id))
    return TokenResponse(access_token=token, expires_in_seconds=ttl)


async def _nearest_shift(
    session: AsyncSession, *, caller: Caller, at: datetime
) -> Shift | None:
    """The shift this clock event most likely belongs to.

    Anything starting within six hours either side is a candidate, and the
    closest wins. Someone arriving twenty minutes early for a shift should be
    matched to it; someone clocking out eight hours later should be matched to
    the same one by the clock-out, which is why the window is generous.
    """
    window = timedelta(hours=6)
    result = await session.execute(
        select(Shift)
        .where(
            Shift.tenant_id == caller.tenant_id,
            Shift.employee_id == caller.employee_id,
            Shift.scheduled_start >= at - window,
            Shift.scheduled_start <= at + window,
        )
        .order_by(Shift.scheduled_start)
    )
    shifts = list(result.scalars())
    if not shifts:
        return None
    return min(shifts, key=lambda shift: abs(shift.scheduled_start - at))


async def _record_event(
    *, kind: str, caller: Caller, session: AsyncSession
) -> ClockEventResponse:
    now = datetime.now(UTC)
    shift = await _nearest_shift(session, caller=caller, at=now)

    minutes_late: int | None = None
    if shift is not None and kind == "in":
        minutes_late = max(0, int((now - shift.scheduled_start).total_seconds() // 60))

    event = ClockEvent(
        tenant_id=caller.tenant_id,
        employee_id=caller.employee_id,
        shift_id=shift.id if shift else None,
        kind=kind,
        happened_at=now,
        photo_key="",
    )
    session.add(event)

    # Flush rather than commit, to obtain the generated id while keeping
    # everything in one transaction. The key names the event, so the id has to
    # exist before the key can be built.
    await session.flush()
    event.photo_key = storage.photo_key(tenant_id=caller.tenant_id, event_id=event.id)
    await session.commit()

    punctuality = "unknown"
    if minutes_late is not None:
        punctuality = "late" if minutes_late > settings.late_after_minutes else "on_time"
    observability.clock_events.labels(kind, punctuality).inc()

    log(
        logger,
        logging.INFO,
        "clock event recorded",
        event_id=str(event.id),
        kind=kind,
        shift_id=str(shift.id) if shift else None,
        minutes_late=minutes_late,
    )

    return ClockEventResponse(
        event_id=event.id,
        kind=kind,
        happened_at=now,
        shift_id=shift.id if shift else None,
        minutes_late=minutes_late,
        photo_upload_url=storage.presigned_put(event.photo_key),
        photo_upload_expires_in_seconds=settings.photo_upload_ttl_seconds,
    )


@app.post("/v1/clock-in", response_model=ClockEventResponse)
async def clock_in(caller: CallerDep, session: SessionDep) -> ClockEventResponse:
    return await _record_event(kind="in", caller=caller, session=session)


@app.post("/v1/clock-out", response_model=ClockEventResponse)
async def clock_out(caller: CallerDep, session: SessionDep) -> ClockEventResponse:
    return await _record_event(kind="out", caller=caller, session=session)


@app.post("/v1/events/{event_id}/confirm", response_model=ConfirmResponse)
async def confirm_photo(
    event_id: uuid.UUID, caller: CallerDep, session: SessionDep
) -> ConfirmResponse:
    """The client has uploaded its photo. Verify it and queue the work.

    Safe to call twice. A phone on a bad connection will retry, and a second
    call must not create a second job or a second analysis row.
    """
    result = await session.execute(
        select(ClockEvent).where(
            ClockEvent.id == event_id,
            ClockEvent.tenant_id == caller.tenant_id,
            ClockEvent.employee_id == caller.employee_id,
        )
    )
    event = result.scalar_one_or_none()
    if event is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="no such event")

    if not await storage.object_exists(event.photo_key):
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="the photo has not arrived in storage yet",
        )

    existing = await session.execute(
        select(PhotoAnalysis).where(PhotoAnalysis.clock_event_id == event.id)
    )
    analysis = existing.scalar_one_or_none()

    if analysis is None:
        analysis = PhotoAnalysis(
            tenant_id=caller.tenant_id, clock_event_id=event.id, status="pending"
        )
        session.add(analysis)
        event.photo_confirmed = True
        await session.commit()

        # Published after the commit. Publishing first would risk a worker
        # picking up a job for a row that was never written. The other order
        # risks a row with no job, which the worker is written to tolerate and a
        # sweep can repair. Neither order is atomic across two systems, and
        # choosing which way to fail is the whole of the decision.
        await messaging.publish_photo_job(
            tenant_id=caller.tenant_id, clock_event_id=event.id
        )
        observability.photo_jobs_published.inc()
        log(logger, logging.INFO, "photo job queued", event_id=str(event.id))

    return ConfirmResponse(
        event_id=event.id,
        photo_confirmed=event.photo_confirmed,
        analysis_status=analysis.status,
    )


@app.get("/v1/shifts/today", response_model=TodayResponse)
async def shifts_today(
    caller: CallerDep,
    session: SessionDep,
    location: str | None = Query(default=None, max_length=120),
) -> TodayResponse:
    """Who is on, who is late, who never arrived.

    KNOWN GAP. Any employee with a token can read this for their whole tenant,
    because there are no roles yet. A shop floor assistant can therefore see the
    full roster. Roles belong here and are not built.

    KNOWN GAP. The day is calculated in UTC, so a location several hours from
    UTC will see a day that does not match the one its staff are working. Per
    tenant time zones belong here and are not built.
    """
    now = datetime.now(UTC)
    day_start = now.replace(hour=0, minute=0, second=0, microsecond=0)
    day_end = day_start + timedelta(days=1)

    query = (
        select(Shift, Employee)
        .join(Employee, Employee.id == Shift.employee_id)
        .where(
            Shift.tenant_id == caller.tenant_id,
            Shift.scheduled_start >= day_start,
            Shift.scheduled_start < day_end,
        )
        .order_by(Shift.scheduled_start)
    )
    if location:
        query = query.where(Shift.location == location)

    rows = list((await session.execute(query)).all())
    shift_ids = [row[0].id for row in rows]

    # One query for every event of every shift on the screen, rather than one
    # query per shift inside the loop below. With forty people on a rota that is
    # the difference between two queries and eighty-one, at the exact moment
    # three hundred other people are clocking in.
    events_by_shift: dict[uuid.UUID, list[ClockEvent]] = {}
    if shift_ids:
        events = await session.execute(
            select(ClockEvent)
            .where(
                ClockEvent.tenant_id == caller.tenant_id,
                ClockEvent.shift_id.in_(shift_ids),
            )
            .order_by(ClockEvent.happened_at)
        )
        for event in events.scalars():
            events_by_shift.setdefault(event.shift_id, []).append(event)

    statuses: list[ShiftStatus] = []
    for shift, employee in rows:
        events = events_by_shift.get(shift.id, [])
        first_in = next((e.happened_at for e in events if e.kind == "in"), None)
        last_out = next(
            (e.happened_at for e in reversed(events) if e.kind == "out"), None
        )

        minutes_late: int | None = None
        if first_in is not None:
            minutes_late = max(0, int((first_in - shift.scheduled_start).total_seconds() // 60))

        if last_out is not None:
            state = "finished"
        elif first_in is not None:
            state = "late" if (minutes_late or 0) > settings.late_after_minutes else "on_shift"
        elif now > shift.scheduled_start + timedelta(minutes=settings.late_after_minutes):
            state = "no_show"
        else:
            state = "awaiting"

        statuses.append(
            ShiftStatus(
                shift_id=shift.id,
                employee_id=employee.id,
                employee_name=employee.full_name,
                staff_number=employee.staff_number,
                location=shift.location,
                scheduled_start=shift.scheduled_start,
                scheduled_end=shift.scheduled_end,
                clocked_in_at=first_in,
                clocked_out_at=last_out,
                state=state,
                minutes_late=minutes_late,
            )
        )

    return TodayResponse(location=location, generated_at=now, shifts=statuses)
