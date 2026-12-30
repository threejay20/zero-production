"""The queue between a clock-in and the work that happens afterwards.

WHY THERE IS A QUEUE AT ALL.

An employee pressing a button at the start of their shift should wait for one
database write and nothing else. Shrinking a photo and fingerprinting it takes
long enough to notice, fails sometimes, and matters to nobody in the next five
seconds. Putting it on a queue means the slow, failure prone part cannot make the
fast, important part slow or failure prone.

It also decouples the two in capacity terms. At a shift boundary the API needs to
absorb eleven times its usual traffic within a minute, while the work behind the
queue can be drained over the following ten. Without the queue both would have to
be sized for the spike.

WHAT A DEAD LETTER QUEUE IS FOR.

A message that fails is retried. A message that fails every time is retried for
ever, and one corrupt photo can occupy a worker permanently while the real queue
grows behind it. So a message that has been rejected is routed to a second queue
instead of going back on the first, where it waits to be looked at by a person
and stops consuming anything.
"""

from __future__ import annotations

import json
import uuid
from typing import Any

import aio_pika

from shiftpilot.config import get_settings

_settings = get_settings()

_DEAD_LETTER_EXCHANGE = "shiftpilot.dead-letter"
_DEAD_LETTER_QUEUE = f"{_settings.photo_queue_name}.dead-letter"

_connection: aio_pika.abc.AbstractRobustConnection | None = None
_channel: aio_pika.abc.AbstractChannel | None = None


async def connect() -> aio_pika.abc.AbstractChannel:
    """Open a connection and declare everything this application needs.

    connect_robust reconnects on its own when the broker restarts, which it will,
    because the broker is a pod like anything else.

    Declaring the queues here rather than somewhere separate means a fresh
    environment works with no setup step. Declarations are idempotent, so every
    process doing this at startup costs nothing, but they must agree exactly:
    declaring an existing queue with different settings is an error, and it is
    the usual reason a worker will not start after someone changed a value here
    and did not delete the old queue.
    """
    global _connection, _channel

    if _channel is not None and not _channel.is_closed:
        return _channel

    _connection = await aio_pika.connect_robust(_settings.rabbitmq_url)
    _channel = await _connection.channel(publisher_confirms=True)
    await _channel.set_qos(prefetch_count=_settings.worker_prefetch)

    dead_letter = await _channel.declare_exchange(
        _DEAD_LETTER_EXCHANGE, aio_pika.ExchangeType.DIRECT, durable=True
    )
    dead_queue = await _channel.declare_queue(_DEAD_LETTER_QUEUE, durable=True)
    await dead_queue.bind(dead_letter, routing_key=_settings.photo_queue_name)

    await _channel.declare_queue(
        _settings.photo_queue_name,
        durable=True,
        arguments={
            "x-dead-letter-exchange": _DEAD_LETTER_EXCHANGE,
            "x-dead-letter-routing-key": _settings.photo_queue_name,
        },
    )
    return _channel


async def close() -> None:
    global _connection, _channel
    if _connection is not None and not _connection.is_closed:
        await _connection.close()
    _connection = None
    _channel = None


async def publish_photo_job(*, tenant_id: uuid.UUID, clock_event_id: uuid.UUID) -> None:
    """Hand one photo to the workers.

    DELIVERY MODE PERSISTENT writes the message to disk before the broker
    acknowledges it, so a broker restart does not quietly lose work. It costs a
    disk write per message, which is the correct trade here: these messages
    represent a legal record of someone's working hours.

    Note what this does NOT guarantee. The database write and this publish are
    two separate systems, so a process that dies between them leaves a clock-in
    with no job. The worker is written so that re-running a job is harmless, and
    a periodic sweep for unprocessed events is the honest fix, which is written
    down as outstanding rather than pretended away.
    """
    channel = await connect()
    body = json.dumps(
        {"tenant_id": str(tenant_id), "clock_event_id": str(clock_event_id)}
    ).encode()

    await channel.default_exchange.publish(
        aio_pika.Message(
            body=body,
            content_type="application/json",
            delivery_mode=aio_pika.DeliveryMode.PERSISTENT,
        ),
        routing_key=_settings.photo_queue_name,
    )


def read_photo_job(body: bytes) -> dict[str, Any]:
    payload = json.loads(body)
    return {
        "tenant_id": uuid.UUID(payload["tenant_id"]),
        "clock_event_id": uuid.UUID(payload["clock_event_id"]),
    }


async def ping() -> None:
    """Prove the broker is reachable, for the readiness check."""
    await connect()
