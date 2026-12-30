"""Unit tests that need no database, no broker and no storage.

That restriction is the point. These run in a few seconds on every pull request,
on a runner with nothing installed, which is what makes them worth running on
every pull request. Anything needing a live PostgreSQL belongs in the integration
stage after the image is built and deployed, not here.
"""

from __future__ import annotations

import io
import os
import uuid

import pytest

os.environ.setdefault("SHIFTPILOT_DATABASE_URL", "postgresql+psycopg://x:x@localhost/x")
os.environ.setdefault("SHIFTPILOT_RABBITMQ_URL", "amqp://x:x@localhost:5672/")
os.environ.setdefault("SHIFTPILOT_S3_BUCKET", "test")
os.environ.setdefault("SHIFTPILOT_S3_ACCESS_KEY_ID", "test")
os.environ.setdefault("SHIFTPILOT_S3_SECRET_ACCESS_KEY", "test")
os.environ.setdefault("SHIFTPILOT_TOKEN_SIGNING_KEY", "test-key-not-a-real-one")

from PIL import Image  # noqa: E402

from shiftpilot.security import TokenError, hash_pin, issue_token, read_token, verify_pin  # noqa: E402
from shiftpilot.worker.main import _fingerprint, _process_image  # noqa: E402


def test_pin_verifies_and_wrong_pin_does_not():
    stored = hash_pin("4821")
    assert verify_pin(stored, "4821")
    assert not verify_pin(stored, "4822")


def test_pin_hash_is_not_the_pin():
    stored = hash_pin("4821")
    assert "4821" not in stored


def test_token_round_trip_carries_employee_and_tenant():
    employee_id = uuid.uuid4()
    tenant_id = uuid.uuid4()

    token, ttl = issue_token(employee_id=employee_id, tenant_id=tenant_id)
    assert ttl > 0

    read_employee, read_tenant = read_token(token)
    assert read_employee == employee_id
    assert read_tenant == tenant_id


def test_a_tampered_token_is_refused():
    token, _ = issue_token(employee_id=uuid.uuid4(), tenant_id=uuid.uuid4())
    head, payload, signature = token.split(".")
    tampered = f"{head}.{payload}.{signature[:-2]}xx"

    with pytest.raises(TokenError):
        read_token(tampered)


def _image(colour: tuple[int, int, int], size: tuple[int, int] = (640, 480)) -> bytes:
    buffer = io.BytesIO()
    Image.new("RGB", size, colour).save(buffer, format="JPEG")
    return buffer.getvalue()


def test_the_same_picture_gives_the_same_fingerprint():
    with Image.open(io.BytesIO(_image((40, 90, 160)))) as first:
        with Image.open(io.BytesIO(_image((40, 90, 160)))) as second:
            assert _fingerprint(first) == _fingerprint(second)


def test_processing_produces_a_smaller_picture():
    original = _image((200, 120, 60), size=(1600, 1200))
    thumbnail, fingerprint = _process_image(original)

    assert len(thumbnail) < len(original)
    assert len(fingerprint) == 16

    with Image.open(io.BytesIO(thumbnail)) as result:
        assert max(result.size) <= 256


def test_rubbish_is_rejected_rather_than_guessed_at():
    with pytest.raises(Exception):
        _process_image(b"this is not an image")
