FROM python:3.12-slim

# uv binary copied from its official image, pinned to the version used locally
COPY --from=ghcr.io/astral-sh/uv:0.11.17 /uv /bin/uv

WORKDIR /app

# Dependencies first, so code changes don't reinstall them (Docker layer caching)
COPY pyproject.toml uv.lock ./
RUN uv sync --frozen --no-dev --no-install-project

COPY ingest/ ingest/

# Don't run as root inside the container
RUN useradd --uid 10001 --no-create-home collector
USER collector

ENV PYTHONUNBUFFERED=1 \
    COLLECTOR_ROOT=/data

CMD ["/app/.venv/bin/python", "-m", "ingest.collector"]
