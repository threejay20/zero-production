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
os.environ.setdefault("SHIFTPILOT_S3_REGION", "garage")
os.environ.setdefault("SHIFTPILOT_S3_ACCESS_KEY_ID", "test")
os.environ.setdefault("SHIFTPILOT_S3_SECRET_ACCESS_KEY", "test")
os.environ.setdefault("SHIFTPILOT_TOKEN_SIGNING_KEY", "a-test-key-long-enough-to-satisfy-the-minimum")

from PIL import Image, UnidentifiedImageError  # noqa: E402

from shiftpilot.security import (  # noqa: E402
    TokenError,
    hash_pin,
    issue_token,
    read_token,
    verify_pin,
)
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


def _picture(seed: int, size: tuple[int, int] = (640, 480), fmt: str = "JPEG") -> bytes:
    """A picture with actual detail in it.

    A flat colour is a bad test subject for a fingerprint: every pixel equals the
    average, so the result is sixty four identical bits whatever colour you
    choose, and a broken implementation would pass. This draws a gradient so the
    bits mean something.
    """
    image = Image.new("RGB", size)
    pixels = image.load()
    for y in range(size[1]):
        for x in range(size[0]):
            pixels[x, y] = ((x + seed) % 256, (y * 2 + seed) % 256, (x * y + seed) % 256)

    buffer = io.BytesIO()
    image.save(buffer, format=fmt)
    return buffer.getvalue()


def test_the_same_picture_gives_the_same_fingerprint():
    raw = _picture(0)
    with Image.open(io.BytesIO(raw)) as first, Image.open(io.BytesIO(raw)) as second:
        assert _fingerprint(first) == _fingerprint(second)


def test_a_fingerprint_is_not_all_one_value():
    with Image.open(io.BytesIO(_picture(0))) as image:
        result = _fingerprint(image)
    assert result not in ("0000000000000000", "ffffffffffffffff")


def test_different_pictures_give_different_fingerprints():
    with Image.open(io.BytesIO(_picture(0))) as first:
        with Image.open(io.BytesIO(_picture(120))) as second:
            assert _fingerprint(first) != _fingerprint(second)


def test_processing_produces_a_smaller_picture():
    original = _picture(7, size=(1600, 1200))
    thumbnail, fingerprint = _process_image(original)

    assert len(thumbnail) < len(original)
    assert len(fingerprint) == 16

    with Image.open(io.BytesIO(thumbnail)) as result:
        assert max(result.size) <= 256


def test_only_jpeg_is_accepted():
    """Formats the product does not use are refused rather than decoded.

    Every advisory found in the first image scan was in a decoder for a format
    this application never handles. Refusing them is what keeps the next set of
    advisories from being reachable.
    """
    for unwanted in ("PNG", "TIFF", "BMP", "GIF"):
        with pytest.raises(UnidentifiedImageError):
            _process_image(_picture(0, size=(64, 64), fmt=unwanted))


def test_rubbish_is_rejected_rather_than_guessed_at():
    with pytest.raises(UnidentifiedImageError):
        _process_image(b"this is not an image")
