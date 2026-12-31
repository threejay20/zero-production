"""Object storage, reached through the S3 API.

The same code talks to MinIO in the pre-production cluster and to S3 in
production. The only differences are the endpoint, the credentials and the
addressing style, all of which are configuration.

WHY PHOTOS DO NOT TRAVEL THROUGH THE API.

A clock-in photo is a few hundred kilobytes. Eleven times the usual traffic
arrives inside sixty seconds at every shift boundary, three times a day, and if
each of those requests carried its photo through the API then the API would need
memory proportional to how many people happened to press the button at once.
That is the worst possible shape for an autoscaler, because the thing that makes
it run out of memory is the thing that makes it slow to start more copies.

So the API hands back a short lived link that lets the client write one object to
one key, and the bytes go from the phone to storage without passing through
anything we have to scale. The API's memory stays flat no matter how many photos
are in flight.

WHAT THAT LINK DOES NOT CONTROL.

A presigned PUT grants write access to one key for a few minutes. It does not
limit how many bytes arrive. Whoever holds the link can put a very large file
there, so anything that later reads the object has to check its size first
rather than trusting that a photo is photo sized.
"""

from __future__ import annotations

import asyncio
import uuid
from datetime import UTC, datetime

import boto3
from botocore.client import Config

from shiftpilot.config import get_settings

_settings = get_settings()

# One client per process. Creating a boto3 client is expensive enough that doing
# it per request shows up under load, and the client is safe to share.
_client = boto3.client(
    "s3",
    endpoint_url=_settings.s3_endpoint_url,
    region_name=_settings.s3_region,
    aws_access_key_id=_settings.s3_access_key_id,
    aws_secret_access_key=_settings.s3_secret_access_key,
    config=Config(
        signature_version="s3v4",
        s3={"addressing_style": "path" if _settings.s3_force_path_style else "virtual"},
        # Fail rather than hang. A worker blocked for two minutes on a storage
        # call it will never get an answer to is a worker that is not doing the
        # job the queue is holding for it.
        connect_timeout=3,
        read_timeout=10,
        retries={"max_attempts": 3, "mode": "standard"},
    ),
)


def photo_key(*, tenant_id: uuid.UUID, event_id: uuid.UUID) -> str:
    """Where a clock-in photo lives.

    The tenant comes first so that a prefix can be granted, listed, counted or
    deleted per customer without touching anyone else's objects, and the date
    comes next so that a lifecycle rule can expire old photos by prefix.
    """
    day = datetime.now(UTC).strftime("%Y/%m/%d")
    return f"clock-in/{tenant_id}/{day}/{event_id}.jpg"


def thumbnail_key(original_key: str) -> str:
    return original_key.replace("clock-in/", "thumbnail/", 1)


def presigned_put(key: str, *, content_type: str = "image/jpeg") -> str:
    """A link that permits exactly one object to be written, for a few minutes.

    Purely local computation. No request is made to storage, which is why this is
    safe to call directly rather than being pushed onto a thread.
    """
    return _client.generate_presigned_url(
        "put_object",
        Params={
            "Bucket": _settings.s3_bucket,
            "Key": key,
            "ContentType": content_type,
        },
        ExpiresIn=_settings.photo_upload_ttl_seconds,
    )


def presigned_get(key: str) -> str:
    return _client.generate_presigned_url(
        "get_object",
        Params={"Bucket": _settings.s3_bucket, "Key": key},
        ExpiresIn=_settings.photo_upload_ttl_seconds,
    )


def _get_object_bytes(key: str) -> bytes:
    response = _client.get_object(Bucket=_settings.s3_bucket, Key=key)
    return response["Body"].read()


def _put_object_bytes(key: str, body: bytes, content_type: str) -> None:
    _client.put_object(
        Bucket=_settings.s3_bucket, Key=key, Body=body, ContentType=content_type
    )


def _head_object(key: str) -> dict:
    return _client.head_object(Bucket=_settings.s3_bucket, Key=key)


# boto3 is synchronous. These wrappers keep its network calls off the event loop,
# so one slow storage call cannot stall every other request the process is
# serving.


async def get_object_bytes(key: str) -> bytes:
    return await asyncio.to_thread(_get_object_bytes, key)


async def put_object_bytes(key: str, body: bytes, content_type: str) -> None:
    await asyncio.to_thread(_put_object_bytes, key, body, content_type)


async def object_size(key: str) -> int:
    """How many bytes are at this key.

    One small request that answers a question worth asking before reading an
    object of unknown size into memory.
    """
    head = await asyncio.to_thread(_head_object, key)
    return int(head["ContentLength"])


async def object_exists(key: str) -> bool:
    try:
        await asyncio.to_thread(_head_object, key)
        return True
    except Exception:
        # A missing object and an unreachable bucket both arrive here. The caller
        # treats either as "the photo is not there yet", which is the honest
        # answer in both cases and avoids inventing a distinction this code
        # cannot reliably make.
        return False


async def ping() -> None:
    """Prove the bucket is reachable, for the readiness check."""
    await asyncio.to_thread(_client.head_bucket, Bucket=_settings.s3_bucket)
