"""PIN hashing and the tokens the API issues to itself.

There is no identity provider here, deliberately. At twenty-two tenants a
dedicated one is a component to run, patch, back up and explain, in exchange for
federation nobody has asked for. This file is what replaces it, and it is small
enough to read in one sitting, which is the main argument in its favour.

What is given up by not running one: no single sign-on, no social logins, no
device-level multi-factor, and no central place to revoke a session. Revocation
here means waiting for the token to expire, which is why the lifetime is hours
rather than days.
"""

from __future__ import annotations

import uuid
from datetime import UTC, datetime, timedelta

import jwt
from argon2 import PasswordHasher
from argon2.exceptions import VerifyMismatchError, VerificationError

from shiftpilot.config import get_settings

_ALGORITHM = "HS256"

# Argon2id with the library defaults, which are chosen to be slow enough to make
# guessing a four digit PIN expensive. That slowness is the point and it is also
# a cost: every clock-in at a shift boundary pays it, and eleven times the usual
# traffic means eleven times the hashing. If the API becomes processor bound
# during a spike, this function is the first place to look, and the answer is
# more replicas rather than weaker hashing.
_hasher = PasswordHasher()


def hash_pin(pin: str) -> str:
    return _hasher.hash(pin)


def verify_pin(pin_hash: str, pin: str) -> bool:
    """Check a PIN against its hash, returning False rather than raising.

    Every failure path returns the same answer in roughly the same time, so that
    a caller cannot tell a wrong PIN from a malformed hash.
    """
    try:
        _hasher.verify(pin_hash, pin)
        return True
    except (VerifyMismatchError, VerificationError):
        return False


def issue_token(*, employee_id: uuid.UUID, tenant_id: uuid.UUID) -> tuple[str, int]:
    """Return a signed token for this employee and how long it lasts.

    The tenant is inside the token. Every request then derives its tenant from
    the token rather than from anything the caller sends, which is what stops one
    customer reading another customer's data by changing a parameter.
    """
    settings = get_settings()
    now = datetime.now(UTC)
    expires_at = now + timedelta(seconds=settings.token_ttl_seconds)

    payload = {
        "sub": str(employee_id),
        "tid": str(tenant_id),
        "iat": int(now.timestamp()),
        "exp": int(expires_at.timestamp()),
        "iss": "shiftpilot-api",
    }
    token = jwt.encode(payload, settings.token_signing_key, algorithm=_ALGORITHM)
    return token, settings.token_ttl_seconds


class TokenError(Exception):
    pass


def read_token(token: str) -> tuple[uuid.UUID, uuid.UUID]:
    """Verify a token and return the employee and tenant it names.

    The algorithm is pinned. Accepting whatever algorithm the token claims is a
    well known way to be handed a token signed with no algorithm at all.
    """
    settings = get_settings()
    try:
        payload = jwt.decode(
            token,
            settings.token_signing_key,
            algorithms=[_ALGORITHM],
            issuer="shiftpilot-api",
            options={"require": ["exp", "iat", "sub", "iss"]},
        )
    except jwt.PyJWTError as exc:
        raise TokenError(str(exc)) from exc

    try:
        return uuid.UUID(payload["sub"]), uuid.UUID(payload["tid"])
    except (KeyError, ValueError) as exc:
        raise TokenError("token is missing an identity") from exc
