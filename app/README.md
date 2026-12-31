# ShiftPilot

Kavira Technologies' workforce time tracking service. An employee clocks in with
a photo at the start of a shift, a manager sees who is on, who is late and who
never arrived.

## Shape

```
app/
├── requirements.in          what was asked for, minimums only
├── requirements.txt         what gets installed, pinned with checksums
├── requirements-dev.in      tools, constrained by the file above
├── requirements-dev.txt
├── pyproject.toml           linter and test runner settings
├── Dockerfile
├── alembic.ini
├── migrations/              schema changes, run as a Job before a rollout
└── shiftpilot/
    ├── config.py            every setting, from the environment only
    ├── db.py                engine and session handling
    ├── models.py            the five tables
    ├── schemas.py           what goes in and what comes out
    ├── security.py          PIN hashing and the tokens the API signs
    ├── storage.py           S3 compatible object storage
    ├── messaging.py         the queue, and its dead letter queue
    ├── observability.py     JSON logging and Prometheus metrics
    ├── seed.py              demo data, refuses to run in production
    ├── api/                 the HTTP service
    └── worker/              the photo processor
```

Two processes, one image. They differ only in the command used to start them.

```
uvicorn shiftpilot.api.main:app --host 0.0.0.0 --port 8000
python -m shiftpilot.worker.main
```

## The clock-in path

```
client                    API                  storage            queue      worker
  |  POST /v1/clock-in     |                      |                 |          |
  |----------------------->|  write event         |                 |          |
  |  event id + upload link|                      |                 |          |
  |<-----------------------|                      |                 |          |
  |  PUT photo ------------------------------->   |                 |          |
  |  POST confirm          |                      |                 |          |
  |----------------------->|  check it arrived -->|                 |          |
  |                        |  publish ----------------------------->|          |
  |  accepted              |                      |                 |--------->|
  |<-----------------------|                      |<-- fetch photo -----------|
  |                        |                      |<-- write thumbnail -------|
```

The photo never passes through the API. At a shift boundary eleven times the
usual traffic arrives within a minute, every request carrying an image, and an
API that held those images would need memory proportional to how many people
pressed the button at the same moment. Instead the API hands back a link valid
for a few minutes that permits exactly one object to be written, and the bytes go
straight from the phone to storage.

## What the worker will and will not accept

An upload link grants one write to one key and controls nothing about what
arrives there, so the worker treats every object as hostile input.

JPEG only. The decoder is told which formats are acceptable rather than being
left to sniff the bytes and pick one. The first vulnerability scan of this image
found 29 advisories in Pillow, covering TIFF, PDF, FlashPix, GIF, APNG, metafile
and font handling, none of which this product uses and all of which were
reachable before this restriction existed.

Eight megabytes at most, checked before the object is read, because a process
with a memory limit should not read a file of unknown length into it.

Forty million pixels at most, because a small file can describe an enormous
picture, and several of those advisories were exactly that.

## Settings

Every setting is read from the environment with a `SHIFTPILOT_` prefix. The ones
without defaults have none on purpose, so that a missing value stops the process
at startup rather than surfacing later as a confusing failure.

| Variable | Notes |
| --- | --- |
| `SHIFTPILOT_DATABASE_URL` | `postgresql+psycopg://...` |
| `SHIFTPILOT_RABBITMQ_URL` | `amqp://...` |
| `SHIFTPILOT_S3_ENDPOINT_URL` | MinIO's address before production, unset in production so the real AWS endpoint is resolved |
| `SHIFTPILOT_S3_BUCKET` | |
| `SHIFTPILOT_S3_ACCESS_KEY_ID` | from a Secret |
| `SHIFTPILOT_S3_SECRET_ACCESS_KEY` | from a Secret |
| `SHIFTPILOT_TOKEN_SIGNING_KEY` | from a Secret, at least 32 characters, refused at startup if shorter |
| `SHIFTPILOT_ENVIRONMENT` | `development`, `staging` or `production` |
| `SHIFTPILOT_LOG_LEVEL` | |

## Health

`/healthz` answers whether the process is alive and touches nothing external. A
liveness probe that checks the database restarts every pod the moment the
database hiccups, which turns a slow query into an outage.

`/readyz` answers whether this pod can usefully serve traffic, and does check the
database, the broker and the bucket. A pod that cannot reach them should stop
receiving requests without being destroyed.

`/metrics` is Prometheus text. Labels are deliberately few: a tenant id or an
employee id in a label would turn one metric into thousands of stored series.

## Dependencies

`requirements.in` states minimums only. `requirements.txt` is generated from it
and pins everything with checksums, and the image installs from that with
`--require-hashes`.

There are no upper bounds, deliberately. The first scan of the first image found
five critical vulnerabilities already fixed upstream, behind a cap written weeks
earlier out of ordinary caution. The lock file is the control: nothing moves
unless somebody recompiles and commits a diff that gets reviewed.

```
pip-compile --no-header --generate-hashes --strip-extras --allow-unsafe \
    --output-file requirements.txt requirements.in
```

## Running the schema

```
alembic upgrade head
```

As a Job, before the new version rolls out, never inside the application at
startup. Ten pods starting together would each try to alter the same table at the
same moment.

## What is deliberately not here

No roles. Any employee with a token can read the manager view for their whole
tenant.

No per tenant time zones. The manager view calculates its day in UTC, which will
be wrong for a store several hours away from it.

No sweep for clock-ins whose queue message was lost. The database write and the
publish are two systems, and a process dying between them leaves an event with no
job. The worker tolerates a job arriving twice; nothing yet notices a job that
never arrived.

No delay between retries beyond a short pause in the worker. A proper backoff
needs a waiting queue with a time to live, or the delayed message plugin.

No deployment. There are no Kubernetes manifests yet, because PostgreSQL,
RabbitMQ and MinIO have to be running in the cluster first.
