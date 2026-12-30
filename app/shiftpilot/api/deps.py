"""Request scoped dependencies: who is calling, and a database session."""

from __future__ import annotations

import uuid
from dataclasses import dataclass
from typing import Annotated

from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.ext.asyncio import AsyncSession

from shiftpilot.db import get_session
from shiftpilot.security import TokenError, read_token

_bearer = HTTPBearer(auto_error=False)


@dataclass(frozen=True)
class Caller:
    employee_id: uuid.UUID
    tenant_id: uuid.UUID


async def current_caller(
    credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(_bearer)],
) -> Caller:
    """Identify the caller from the token, or refuse.

    THE TENANT COMES FROM THE TOKEN AND NOWHERE ELSE.

    Every query in this application filters on the tenant in this object. No
    endpoint accepts a tenant as a parameter, because the moment one does, one
    customer can read another customer's staff by changing a value in a request,
    and that is the single most expensive bug a multi-tenant product can ship.
    """
    if credentials is None or not credentials.credentials:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="a bearer token is required",
            headers={"WWW-Authenticate": "Bearer"},
        )

    try:
        employee_id, tenant_id = read_token(credentials.credentials)
    except TokenError:
        # Deliberately vague. Telling a caller whether a token was expired,
        # forged or malformed tells them which of those to try next.
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="the token was not accepted",
            headers={"WWW-Authenticate": "Bearer"},
        ) from None

    return Caller(employee_id=employee_id, tenant_id=tenant_id)


CallerDep = Annotated[Caller, Depends(current_caller)]
SessionDep = Annotated[AsyncSession, Depends(get_session)]
