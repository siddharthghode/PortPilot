# syntax=docker/dockerfile:1

FROM python:3.12-slim AS builder

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /build

# Install build toolchain only in builder stage (in case psutil needs compilation)
RUN apt-get update && apt-get install -y --no-install-recommends \
    gcc \
    libc6-dev \
    && rm -rf /var/lib/apt/lists/*

RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"

COPY pyproject.toml ./
COPY portpilot ./portpilot

RUN pip install --upgrade pip setuptools wheel \
    && pip install --no-cache-dir .


FROM python:3.12-slim AS runtime

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PATH="/opt/venv/bin:$PATH"

# Install iproute2 so PortScanner's Linux `ss` socket fallback is available
RUN apt-get update && apt-get install -y --no-install-recommends \
    iproute2 \
    && rm -rf /var/lib/apt/lists/*

RUN groupadd --gid 10001 portpilot \
    && useradd --uid 10001 --gid portpilot --shell /bin/sh --create-home portpilot

WORKDIR /app

COPY --from=builder /opt/venv /opt/venv
RUN chown -R portpilot:portpilot /app

USER portpilot

ENTRYPOINT ["portpilot"]
CMD ["--help"]
