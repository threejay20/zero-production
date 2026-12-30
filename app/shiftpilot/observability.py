"""Logging and metrics.

LOGS ARE JSON, ONE OBJECT PER LINE, AND THEY GO TO STANDARD OUTPUT.

Nothing writes a log file. A container that writes logs to its own filesystem
loses them when it is replaced, which is constantly, and fills a disk shared with
everything else on the node in the meantime. Standard output is collected by the
node and shipped onward, so the application's only job is to say useful things on
one line each.

One line per event matters more than it sounds. A traceback printed across forty
lines becomes forty unrelated entries in a log system, and the one line naming the
error is separated from the one line naming the request it belonged to.

Every line carries a request id. Without it, finding the three log lines belonging
to one failing clock-in among several thousand produced in the same second is a
matter of luck.

METRICS ARE DELIBERATELY FEW.

Each distinct combination of label values is a separate series that Prometheus
stores for as long as retention allows. Putting an employee id or a tenant id in a
label looks helpful and quietly turns one metric into thousands, which is how a
monitoring stack ends up using more memory than the thing it monitors. Labels
here are bounded: a handful of routes, a few outcomes.
"""

from __future__ import annotations

import json
import logging
import sys
import time
import uuid
from contextvars import ContextVar

from prometheus_client import Counter, Gauge, Histogram

from shiftpilot.config import get_settings

request_id_var: ContextVar[str] = ContextVar("request_id", default="-")


def new_request_id() -> str:
    return uuid.uuid4().hex[:16]


class JsonFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        payload = {
            "ts": time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(record.created))
            + f".{int(record.msecs):03d}Z",
            "level": record.levelname,
            "logger": record.name,
            "msg": record.getMessage(),
            "request_id": request_id_var.get(),
        }

        extra = getattr(record, "fields", None)
        if isinstance(extra, dict):
            payload.update(extra)

        if record.exc_info:
            # Flattened onto the same line, for the reason given above.
            payload["error"] = self.formatException(record.exc_info).replace("\n", " | ")

        return json.dumps(payload, default=str)


def configure_logging() -> None:
    settings = get_settings()

    handler = logging.StreamHandler(stream=sys.stdout)
    handler.setFormatter(JsonFormatter())

    root = logging.getLogger()
    root.handlers.clear()
    root.addHandler(handler)
    root.setLevel(settings.log_level.upper())

    # uvicorn installs its own handlers and would otherwise print its own format
    # alongside this one, producing two shapes of log line from one process.
    for name in ("uvicorn", "uvicorn.error", "uvicorn.access"):
        logger = logging.getLogger(name)
        logger.handlers.clear()
        logger.propagate = True


def log(logger: logging.Logger, level: int, message: str, **fields: object) -> None:
    """Log a message with structured fields attached rather than interpolated.

    `log(logger, logging.INFO, "clock in accepted", event_id=..., late=4)` beats
    an f-string, because the fields stay machine readable on the way out.
    """
    logger.log(level, message, extra={"fields": fields})


http_requests = Counter(
    "shiftpilot_http_requests_total",
    "HTTP requests handled.",
    labelnames=("method", "route", "status"),
)

http_duration = Histogram(
    "shiftpilot_http_request_duration_seconds",
    "How long requests took.",
    labelnames=("method", "route"),
    # Tuned for this application rather than left at the defaults. The clock-in
    # path should be a few milliseconds, so the useful detail is all below half a
    # second, and anything past two seconds is a problem whose exact size does
    # not matter.
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.0, 5.0),
)

clock_events = Counter(
    "shiftpilot_clock_events_total",
    "Clock events recorded.",
    labelnames=("kind", "punctuality"),
)

photo_jobs_published = Counter(
    "shiftpilot_photo_jobs_published_total",
    "Photo analysis jobs placed on the queue.",
)

photo_jobs_handled = Counter(
    "shiftpilot_photo_jobs_handled_total",
    "Photo analysis jobs finished by a worker.",
    labelnames=("outcome",),
)

photo_job_duration = Histogram(
    "shiftpilot_photo_job_duration_seconds",
    "How long a worker spent on one photo.",
    buckets=(0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0, 30.0),
)

worker_in_flight = Gauge(
    "shiftpilot_worker_in_flight",
    "Photos being processed by this worker right now.",
)
