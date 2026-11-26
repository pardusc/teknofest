# syntax=docker/dockerfile:1

FROM python:3.15-slim

# Debug must be off inside the image; override with -e DJANGO_DEBUG=1 for
# throwaway local containers only.
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    DJANGO_DEBUG=0 \
    PORT=8000

WORKDIR /app

# Dependencies first so source changes do not invalidate the layer.
COPY requirements.txt ./
RUN pip install -r requirements.txt

COPY teknofest ./teknofest

# Static files are collected at build time and served by WhiteNoise.
RUN python teknofest/manage.py collectstatic --noinput

# Unprivileged runtime user that owns the writable paths.
RUN useradd --system --uid 10001 --home-dir /app app \
    && mkdir -p /app/teknofest/media /data \
    && chown -R app:app /app /data

COPY --chmod=0755 deploy/entrypoint.sh /usr/local/bin/entrypoint.sh

USER app
EXPOSE 8000

VOLUME ["/app/teknofest/media", "/data"]

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
