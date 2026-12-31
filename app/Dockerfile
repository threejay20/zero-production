# ShiftPilot. One image, two processes.
#
# Build context is the app directory, not the repository root:
#
#     docker build -f app/Dockerfile -t shiftpilot:dev app
#
# WHY PYTHON 3.12 AND NOT THE NEWEST.
#
# Pillow, psycopg and argon2-cffi all contain compiled code and are installed
# here as prebuilt wheels, which is the entire reason this image is Debian based
# rather than Alpine. Wheels for a brand new Python release appear weeks or
# months after the release itself, and a missing wheel does not fail loudly, it
# quietly falls back to compiling from source, which needs a compiler that is
# deliberately not in the final image. Staying one release behind the newest is
# what stops that happening on a Tuesday morning for no visible reason.
#
# The lock file is compiled on this same version, so changing it here without
# recompiling there will install a resolution that was never tested.

ARG PYTHON_VERSION=3.12


# ---------------------------------------------------------------------------
# Stage one: build the environment.
#
# Everything pip does happens here. The caches, the package metadata and
# anything pip needed along the way are left behind in this stage and never
# reach the image that runs in the cluster.
# ---------------------------------------------------------------------------
FROM python:${PYTHON_VERSION}-slim AS builder

ENV PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_ROOT_USER_ACTION=ignore

# A virtual environment rather than the system Python, so that the whole of this
# application's dependencies is one directory that can be copied across in a
# single instruction. The alternative, lifting site-packages out of the system
# Python, means also finding the scripts in /usr/local/bin and getting every
# path right by hand.
RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:${PATH}"

# ONLY THE LOCK FILE HERE, AND THE SOURCE LATER.
#
# Docker reuses a layer when its inputs have not changed. Copying the lock file
# on its own means that editing a Python file leaves this layer untouched and
# the dependencies are not installed again. Copying the whole directory first
# would invalidate everything below it on every change, and reinstalling Pillow
# and psycopg on every push would cost minutes a time for the life of the
# project.
COPY requirements.txt ./

# --require-hashes means every package must carry a checksum and pip must verify
# it. A package replaced upstream, or a mirror serving something it should not,
# stops the build instead of being installed. It also forces the file to be
# fully pinned, so there is no way to add an unpinned line without the build
# refusing it.
#
# --no-deps because requirements.txt already contains the complete set,
# including everything these packages depend on. Without it pip would resolve
# dependencies again and could pull in something the lock file never mentioned.
RUN pip install --require-hashes --no-deps -r requirements.txt


# ---------------------------------------------------------------------------
# Stage two: the image that actually runs.
# ---------------------------------------------------------------------------
FROM python:${PYTHON_VERSION}-slim AS runtime

# Provenance, filled in by the build pipeline. Taking a container that is
# misbehaving in production and finding the exact commit it was built from is
# the difference between an investigation and a guess.
ARG GIT_SHA=unknown
ARG BUILD_TIME=unknown
LABEL org.opencontainers.image.title="shiftpilot" \
      org.opencontainers.image.source="https://github.com/threejay20/zero-production" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.created="${BUILD_TIME}"

# A FIXED NUMERIC IDENTITY, NOT JUST A NAME.
#
# Kubernetes can be told to refuse any image that would run as root, but it
# checks a number, because names only exist inside the image and the kubelet
# cannot see them. Declaring the number here and stating the same number in the
# deployment means two independent things have to agree before this runs, and
# neither of them is root.
RUN groupadd --gid 10001 shiftpilot \
    && useradd --uid 10001 --gid 10001 --no-create-home --shell /usr/sbin/nologin shiftpilot

COPY --from=builder --chown=10001:10001 /opt/venv /opt/venv

WORKDIR /app
COPY --chown=10001:10001 . /app

# Compile now, while the filesystem is still writable, so that starting a
# container does not pay for it and nothing attempts to write a .pyc at runtime.
# This is what lets the pod run with a read-only root filesystem without making
# every start slower.
RUN python -m compileall -q /app/shiftpilot

ENV PATH="/opt/venv/bin:${PATH}" \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONFAULTHANDLER=1

# PYTHONUNBUFFERED matters more than it looks. Without it Python buffers its
# output whenever it is not writing to a terminal, which in a container is
# always. Logs then arrive in batches, and the last few lines before a crash are
# lost exactly when they are the ones worth having.
#
# PYTHONFAULTHANDLER prints a stack trace on a hard crash such as a segmentation
# fault, which is otherwise silent and is the kind of thing a compiled image
# library can produce on a malformed file.

USER 10001:10001

EXPOSE 8000

# NO DEFAULT COMMAND, ON PURPOSE.
#
# This image runs nothing unless told what to run, so every deployment states
# its own command and anyone reading a manifest can see exactly what that pod
# does without opening this file. The cost is that `docker run` with no command
# will refuse, which is accepted.
#
# The three commands are, in exec form so the process is process one in the
# container and receives SIGTERM directly:
#
#   API
#     ["uvicorn", "shiftpilot.api.main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1"]
#
#   Worker
#     ["python", "-m", "shiftpilot.worker.main"]
#
#   Schema, as a Job before a rollout
#     ["alembic", "upgrade", "head"]
#
# Written as a list and never as a single string. A single string is handed to a
# shell, the shell becomes process one, the shell does not pass signals on, and
# the worker's shutdown handling becomes dead code that looks perfectly correct.
#
# NOTE FOR THE DEPLOYMENT. With a read-only root filesystem this image still
# needs somewhere writable at /tmp, which the pod should provide as an emptyDir.
#
# NOTE ON TIME ZONES. Per tenant time zones are a known gap in the application.
# When they arrive, zoneinfo will find data through the Python tzdata package,
# which is already in the lock file. It is there as a dependency of boto3's date
# handling rather than because anything asked for it, so it is a capability held
# by accident. If boto3 ever goes, add tzdata to requirements.in deliberately
# rather than discovering the gap through a wrong shift time.
