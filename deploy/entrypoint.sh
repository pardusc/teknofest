#!/bin/sh
# Apply database migrations, then either run the given command or start
# Gunicorn. With multiple replicas, run migrate once instead (see
# docs/deployment.md).
set -eu

python teknofest/manage.py migrate --noinput

if [ "$#" -gt 0 ]; then
    exec "$@"
fi

exec gunicorn \
    --chdir teknofest \
    --bind "0.0.0.0:${PORT:-8000}" \
    --workers "${GUNICORN_WORKERS:-3}" \
    --access-logfile - \
    teknofest.wsgi:application
