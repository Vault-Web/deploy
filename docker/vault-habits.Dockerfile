FROM python:3.14-slim@sha256:f57c4c23b985d95deea5bc5249e2f9c8a512b4cc9d5d3fd31900cbd2f5f0a604 AS python-base
ENV UV_COMPILE_BYTECODE=1 \
    PYSETUP_PATH="/opt/pysetup" \
    VENV_PATH="/opt/pysetup/.venv"
ENV PATH="$VENV_PATH/bin:$PATH"

FROM python-base AS builder-base
RUN apt-get update && apt-get install --no-install-recommends -y \
        build-essential \
        libffi-dev \
        libssl-dev \
        curl \
        ca-certificates \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

WORKDIR $PYSETUP_PATH
ADD https://astral.sh/uv/0.5.26/install.sh /uv-installer.sh
RUN sh /uv-installer.sh && rm /uv-installer.sh
ENV PATH="/root/.local/bin/:$PATH"

COPY services/vault-habits/uv.lock services/vault-habits/pyproject.toml ./
RUN uv sync --frozen --no-install-project --no-dev -v

ENV NICEGUI_LIB_PATH="$VENV_PATH/lib/python*/site-packages/nicegui/elements/lib"
RUN for path in $(ls -d $NICEGUI_LIB_PATH); do \
    rm -rf "$path/mermaid/" && \
    rm -rf "$path/plotly/" && \
    rm -rf "$path/vanilla-jsoneditor/"; \
done

FROM python-base AS production
EXPOSE 8080
COPY --from=builder-base $PYSETUP_PATH $PYSETUP_PATH
WORKDIR /app
COPY services/vault-habits/start.sh .
COPY services/vault-habits/beaverhabits ./beaverhabits
COPY services/vault-habits/statics ./statics
COPY services/vault-habits/healthcheck.py .
# Set ownership before Compose initializes the persistent SQLite volume.
RUN mkdir -p /app/.user && \
    chmod -R g+w /app && \
    chown -R nobody /app
USER nobody

# Gunicorn 25.1.0 can deadlock while forking a worker with the control socket enabled.
ENV GUNICORN_CMD_ARGS=--no-control-socket

HEALTHCHECK --interval=30s --timeout=3s --retries=3 \
    CMD python healthcheck.py

CMD ["sh", "start.sh", "prd"]
