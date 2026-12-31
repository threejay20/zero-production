"""The photo worker.

Takes one message at a time, fetches the photo, produces a thumbnail and a
fingerprint, and records the result.

IT HANDLES SIGTERM, AND THAT IS NOT OPTIONAL.

When Kubernetes removes this pod it sends SIGTERM to process one and then waits
for terminationGracePeriodSeconds before killing it outright. Python's default
response to SIGTERM is to stop immediately, which here means a photo half
processed and a message neither acknowledged nor returned.

So the signal is caught, the consumer stops taking new messages, the one in hand
is finished, and only then does the process exit. A deployment of the worker then
costs nothing instead of producing a handful of orphaned jobs every time.

This only works if this process is actually process one in the container. Start
it through a shell and the shell is process one, the shell does not forward
signals, and everything below is dead code. That is a property of the Dockerfile,
not of this file.

WHAT THIS PROCESS IS TRUSTED WITH, AND HOW LITTLE IT TRUSTS BACK.

Everything it reads was uploaded by whoever held a short lived link. That link
grants one write to one key and controls nothing about what arrives there, so
this process treats every object as hostile input: it checks the size before
reading it, it refuses anything that is not the one format the product uses, and
it caps how large a picture may claim to be.

Those three limits exist because of the first vulnerability scan, on 2026-12-31,
which found twenty nine advisories in Pillow covering TIFF, PDF, FlashPix, GIF,
APNG, metafile and font handling. None of those formats are part of this
product, and all of them were reachable, because asking Pillow to open a file
without saying which formats are acceptable lets it pick a decoder by sniffing
the bytes. Upgrading Pillow fixed those particular advisories. Not handing it
formats nobody asked for is what keeps the next set from mattering.
"""

from __future__ import annotations

import asyncio
import io
import logging
import signal
import time
import uuid
from datetime import UTC, datetime

import aio_pika
from PIL import Image, UnidentifiedImageError
from sqlalchemy import select

from shiftpilot import db, messaging, observability, storage
from shiftpilot.config import get_settings
from shiftpilot.db import SessionFactory
from shiftpilot.models import ClockEvent, PhotoAnalysis
from shiftpilot.observability import log, request_id_var

logger = logging.getLogger("shiftpilot.worker")
settings = get_settings()

MAX_ATTEMPTS = 3

# THE ONLY FORMAT THIS PRODUCT ACCEPTS.
#
# The API issues upload links for .jpg keys with a JPEG content type, so this is
# not a restriction on anything the product does today. It is a restriction on
# everything the product does not do, which is where the risk lives. Widening
# this list is a decision somebody should have to make on purpose.
ACCEPTED_FORMATS = ["JPEG"]

# A small file can describe an enormous picture. Pillow has its own ceiling, but
# it is far above anything a phone produces and it is easy to forget it exists,
# so this one is set from configuration and is visible.
Image.MAX_IMAGE_PIXELS = settings.max_image_pixels

_shutdown = asyncio.Event()


class PhotoRejected(Exception):
    """The object at this key is not something this worker will process.

    Separate from an ordinary failure because retrying will not help: the file
    will be exactly as wrong in thirty seconds.
    """


def _fingerprint(image: Image.Image) -> str:
    """A 64 bit average hash of the picture.

    Shrink to eight by eight, drop the colour, and record for each pixel whether
    it is brighter than the average. Two photographs of the same face in the same
    doorway produce nearly the same bits, while two different people do not.

    This is not face recognition and makes no claim to be. It is a cheap signal
    that two clock-ins under different staff numbers look like the same picture,
    which is the fraud the product cares about, and it is deliberately something
    a person reviews rather than something that locks anyone out by itself.
    """
    small = image.convert("L").resize((8, 8), Image.Resampling.LANCZOS)

    # get_flattened_data rather than getdata, which is deprecated and disappears
    # in Pillow 14 in October 2027. Since this repository no longer puts upper
    # bounds on dependency versions, a routine recompile after that date would
    # otherwise take the removal rather than a warning.
    pixels = list(small.get_flattened_data())
    average = sum(pixels) / len(pixels)

    bits = 0
    for index, value in enumerate(pixels):
        if value >= average:
            bits |= 1 << index
    return f"{bits:016x}"


def _process_image(raw: bytes) -> tuple[bytes, str]:
    """Return the thumbnail bytes and the fingerprint.

    Pure computation, no network, and it holds the whole image in memory while it
    runs. That is why the worker takes one message at a time by default: the
    memory this uses is the memory the pod needs, multiplied by how many photos
    it is willing to hold at once.
    """
    with Image.open(io.BytesIO(raw), formats=ACCEPTED_FORMATS) as image:
        image.load()
        fingerprint = _fingerprint(image)

        image.thumbnail(
            (settings.thumbnail_max_pixels, settings.thumbnail_max_pixels),
            Image.Resampling.LANCZOS,
        )
        buffer = io.BytesIO()
        image.convert("RGB").save(buffer, format="JPEG", quality=80, optimize=True)
        return buffer.getvalue(), fingerprint


async def _handle(tenant_id: uuid.UUID, clock_event_id: uuid.UUID) -> None:
    async with SessionFactory() as session:
        result = await session.execute(
            select(PhotoAnalysis, ClockEvent)
            .join(ClockEvent, ClockEvent.id == PhotoAnalysis.clock_event_id)
            .where(
                PhotoAnalysis.clock_event_id == clock_event_id,
                PhotoAnalysis.tenant_id == tenant_id,
            )
        )
        row = result.first()
        if row is None:
            # The job arrived before its row, or the row is gone. Not an error
            # worth retrying for ever.
            log(
                logger,
                logging.WARNING,
                "no analysis row for this job",
                clock_event_id=str(clock_event_id),
            )
            return

        analysis, event = row

        if analysis.status == "done":
            # Already handled. Messages can be delivered more than once, so
            # every handler has to be safe to run twice.
            log(logger, logging.INFO, "job already done", clock_event_id=str(clock_event_id))
            return

        analysis.attempts += 1
        await session.commit()

        # SIZE BEFORE BYTES. One cheap request, asked before reading an object of
        # unknown length into a process with a memory limit.
        size = await storage.object_size(event.photo_key)
        if size > settings.max_photo_bytes:
            raise PhotoRejected(
                f"photo is {size} bytes, limit is {settings.max_photo_bytes}"
            )

        raw = await storage.get_object_bytes(event.photo_key)
        thumbnail, fingerprint = await asyncio.to_thread(_process_image, raw)

        thumb_key = storage.thumbnail_key(event.photo_key)
        await storage.put_object_bytes(thumb_key, thumbnail, "image/jpeg")

        analysis.thumbnail_key = thumb_key
        analysis.fingerprint = fingerprint
        analysis.status = "done"
        analysis.failure_reason = None
        analysis.processed_at = datetime.now(UTC)
        await session.commit()

        # Look for the same picture used by somebody else in this tenant. A hit
        # is a flag for a human, not a decision.
        duplicates = await session.execute(
            select(PhotoAnalysis.clock_event_id)
            .where(
                PhotoAnalysis.tenant_id == tenant_id,
                PhotoAnalysis.fingerprint == fingerprint,
                PhotoAnalysis.clock_event_id != clock_event_id,
            )
            .limit(5)
        )
        matches = [str(value) for value in duplicates.scalars()]
        if matches:
            log(
                logger,
                logging.WARNING,
                "photo matches an earlier clock-in",
                clock_event_id=str(clock_event_id),
                matches=matches,
            )

        log(
            logger,
            logging.INFO,
            "photo processed",
            clock_event_id=str(clock_event_id),
            source_bytes=size,
            thumbnail_bytes=len(thumbnail),
        )


async def _mark_failed(clock_event_id: uuid.UUID, reason: str) -> None:
    async with SessionFactory() as session:
        result = await session.execute(
            select(PhotoAnalysis).where(PhotoAnalysis.clock_event_id == clock_event_id)
        )
        analysis = result.scalar_one_or_none()
        if analysis is not None:
            analysis.status = "failed"
            analysis.failure_reason = reason[:400]
            analysis.processed_at = datetime.now(UTC)
            await session.commit()


async def _on_message(message: aio_pika.abc.AbstractIncomingMessage) -> None:
    request_id_var.set(observability.new_request_id())
    started = time.perf_counter()
    observability.worker_in_flight.inc()

    try:
        job = messaging.read_photo_job(message.body)
        clock_event_id = job["clock_event_id"]

        try:
            await _handle(job["tenant_id"], clock_event_id)
            await message.ack()
            observability.photo_jobs_handled.labels("ok").inc()

        except (PhotoRejected, UnidentifiedImageError, OSError) as exc:
            # The object is too large, is not a JPEG, or is not a usable image at
            # all. None of those improve on a second attempt, so it goes straight
            # to the dead letter queue for somebody to look at.
            await _mark_failed(clock_event_id, f"rejected: {exc}")
            await message.reject(requeue=False)
            observability.photo_jobs_handled.labels("rejected").inc()
            log(
                logger,
                logging.ERROR,
                "photo rejected",
                clock_event_id=str(clock_event_id),
                exc_info=True,
            )

        except Exception as exc:  # noqa: BLE001
            attempts = await _attempts(clock_event_id)
            if attempts >= MAX_ATTEMPTS:
                await _mark_failed(clock_event_id, f"gave up after {attempts}: {exc}")
                await message.reject(requeue=False)
                observability.photo_jobs_handled.labels("dead-lettered").inc()
                log(
                    logger,
                    logging.ERROR,
                    "job dead lettered",
                    clock_event_id=str(clock_event_id),
                    attempts=attempts,
                    exc_info=True,
                )
            else:
                # Returned to the queue to be tried again. The sleep exists
                # because a plain requeue is redelivered at once, and a failing
                # job with no pause becomes a loop that burns a processor and
                # fills the logs. A proper delay needs a waiting queue with a
                # time to live, or the delayed message plugin, and is written
                # down as outstanding rather than faked well.
                await asyncio.sleep(2)
                await message.nack(requeue=True)
                observability.photo_jobs_handled.labels("retried").inc()
                log(
                    logger,
                    logging.WARNING,
                    "job failed, returning to the queue",
                    clock_event_id=str(clock_event_id),
                    attempts=attempts,
                    exc_info=True,
                )
    finally:
        observability.worker_in_flight.dec()
        observability.photo_job_duration.observe(time.perf_counter() - started)


async def _attempts(clock_event_id: uuid.UUID) -> int:
    async with SessionFactory() as session:
        result = await session.execute(
            select(PhotoAnalysis.attempts).where(
                PhotoAnalysis.clock_event_id == clock_event_id
            )
        )
        return result.scalar_one_or_none() or MAX_ATTEMPTS


def _install_signal_handlers(loop: asyncio.AbstractEventLoop) -> None:
    for sig in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(sig, _shutdown.set)


async def main() -> None:
    observability.configure_logging()
    log(
        logger,
        logging.INFO,
        "worker starting",
        environment=settings.environment,
        accepted_formats=ACCEPTED_FORMATS,
        max_photo_bytes=settings.max_photo_bytes,
    )

    _install_signal_handlers(asyncio.get_running_loop())

    channel = await messaging.connect()
    queue = await channel.get_queue(settings.photo_queue_name)

    async with queue.iterator() as messages:
        async for message in messages:
            await _on_message(message)
            if _shutdown.is_set():
                log(logger, logging.INFO, "shutdown requested, stopping after this message")
                break

    await messaging.close()
    await db.engine.dispose()
    log(logger, logging.INFO, "worker stopped")


if __name__ == "__main__":
    asyncio.run(main())
