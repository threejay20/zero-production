"""What goes in and what comes out.

These are separate from the database models on purpose. If the API returned
database rows directly then adding a column would change the public contract by
accident, and a column that should never leave the building, such as a PIN hash,
would be one careless change away from being published.
"""

from __future__ import annotations

import uuid
from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field


class TokenRequest(BaseModel):
    tenant_id: uuid.UUID
    staff_number: str = Field(min_length=1, max_length=32)
    pin: str = Field(min_length=4, max_length=32)


class TokenResponse(BaseModel):
    access_token: str
    token_type: str = "bearer"
    expires_in_seconds: int


class ClockEventResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    event_id: uuid.UUID
    kind: str
    happened_at: datetime

    shift_id: uuid.UUID | None
    minutes_late: int | None

    # Where to send the photo, and until when. The client writes the image
    # straight to this link and then calls the confirm endpoint.
    photo_upload_url: str
    photo_upload_expires_in_seconds: int


class ConfirmResponse(BaseModel):
    event_id: uuid.UUID
    photo_confirmed: bool
    analysis_status: str


class ShiftStatus(BaseModel):
    shift_id: uuid.UUID
    employee_id: uuid.UUID
    employee_name: str
    staff_number: str
    location: str
    scheduled_start: datetime
    scheduled_end: datetime

    clocked_in_at: datetime | None
    clocked_out_at: datetime | None

    # One of: on_shift, finished, late, awaiting, no_show.
    state: str
    minutes_late: int | None


class TodayResponse(BaseModel):
    location: str | None
    generated_at: datetime
    shifts: list[ShiftStatus]


class HealthResponse(BaseModel):
    status: str
    checks: dict[str, str] = {}
