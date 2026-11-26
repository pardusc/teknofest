# Deployment guide

The platform consists of two services:

- the Django application (applicants, jury panel, admin, `/api/`);
- Keycloak, the OpenID Connect provider used for applicant and jury logins.

The Django admin keeps its own username/password login; Keycloak identities are
provisioned on first login.

Two deployment layouts are documented:

1. **Without containers** — virtualenv, Gunicorn and a systemd unit behind a
   reverse proxy. Keycloak can run on its own host or in a container.
2. **With containers** — the image built by
   `.github/workflows/container.yml` and `deploy/compose.yaml` (app + Keycloak + its
   PostgreSQL database).

Local development is unchanged: `deploy/.env` is read by `python-dotenv` and
`python teknofest/manage.py runserver` is enough. See `docs/keycloak.md` for the
local Keycloak realm.

## Configuration

All production settings come from environment variables.

| Variable | Required | Description |
| --- | --- | --- |
| `DJANGO_SECRET_KEY` | yes | Long random secret; never the development fallback. |
| `DJANGO_DEBUG` | yes | Set to `0`. |
| `DJANGO_ALLOWED_HOSTS` | yes | Comma-separated host names, e.g. `teknofest.example.org`. |
| `DJANGO_DB_PATH` | containers | SQLite file path; use `/data/db.sqlite3` with a volume. |
| `DJANGO_CSRF_TRUSTED_ORIGINS` | behind HTTPS | Comma-separated origins with scheme, e.g. `https://teknofest.example.org`. |
| `DJANGO_SECURE_PROXY_SSL` | behind a proxy | `1` trusts `X-Forwarded-Proto: https`. |
| `DJANGO_SECURE_COOKIES` | behind HTTPS | `1` marks session and CSRF cookies HTTPS-only. |
| `DJANGO_EMAIL_BACKEND` | optional | Dotted backend path; the console default is for development. |
| `OIDC_OP_ISSUER` | yes | Keycloak realm issuer, e.g. `https://auth.example.org/realms/teknofest`. |
| `OIDC_RP_CLIENT_ID` | yes | Keycloak client id, e.g. `teknofest-web`. |
| `OIDC_RP_CLIENT_SECRET` | yes | Client secret; there is no fallback in code. |

The variables used by `deploy/compose.yaml` are shown in Option B below.

Run `python teknofest/manage.py check --deploy` with production variables before
going live; fix the reported warnings (HSTS and redirects can be handled by the
reverse proxy).

## Option A — without containers

This layout runs the Django app directly on the host. Keycloak can be a package,
a systemd service or a container on another host; from Django it is only an
issuer URL.

### 1. Prepare the host

```bash
sudo apt install python3.15 python3.15-venv nginx
sudo useradd --system --create-home --home-dir /srv/teknofest teknofest
sudo mkdir -p /srv/teknofest
sudo chown teknofest: /srv/teknofest
```

Install the code and dependencies as the service user:

```bash
sudo -u teknofest git clone <repository> /srv/teknofest/app
cd /srv/teknofest/app
python3.15 -m venv .venv
.venv/bin/pip install -r requirements.txt
```

### 2. Environment

Create `/srv/teknofest/app/deploy/.env` (mode `0600`, owned by the service
user) or export the variables from the systemd unit. Production values:

```env
DJANGO_SECRET_KEY=<64-character random string>
DJANGO_DEBUG=0
DJANGO_ALLOWED_HOSTS=teknofest.example.org
DJANGO_CSRF_TRUSTED_ORIGINS=https://teknofest.example.org
DJANGO_SECURE_PROXY_SSL=1
DJANGO_SECURE_COOKIES=1
OIDC_OP_ISSUER=https://auth.example.org/realms/teknofest
OIDC_RP_CLIENT_ID=teknofest-web
OIDC_RP_CLIENT_SECRET=<client secret>
```

### 3. Migrate, collect static files, create the admin

```bash
cd /srv/teknofest/app
.venv/bin/python teknofest/manage.py migrate
.venv/bin/python teknofest/manage.py collectstatic --noinput
.venv/bin/python teknofest/manage.py createsuperuser
```

Static files are served by WhiteNoise from `teknofest/staticfiles`, so Nginx
does not need a `static/` alias.

### 4. Gunicorn and systemd

`/etc/systemd/system/teknofest.service`:

```ini
[Unit]
Description=Pardus Teknofest (Gunicorn)
After=network.target

[Service]
User=teknofest
Group=teknofest
WorkingDirectory=/srv/teknofest/app
EnvironmentFile=/srv/teknofest/app/deploy/.env
ExecStart=/srv/teknofest/app/.venv/bin/gunicorn \
    --chdir teknofest \
    --bind 127.0.0.1:8000 \
    --workers 3 \
    --access-logfile - \
    teknofest.wsgi:application
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
```

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now teknofest
```

Migrations are not run by Gunicorn; run `manage.py migrate` on every deploy
before restarting the service.

### 5. Nginx

Terminate TLS here and forward everything to Gunicorn:

```nginx
server {
    listen 443 ssl http2;
    server_name teknofest.example.org;

    ssl_certificate     /etc/letsencrypt/live/teknofest.example.org/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/teknofest.example.org/privkey.pem;

    # Applicant uploads are limited by the application; keep proxy limit above it.
    client_max_body_size 25m;

    location / {
        proxy_pass http://127.0.0.1:8000;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Real-IP $remote_addr;
    }
}
```

Do **not** add `location /media/ { alias ...; }`. Uploads are protected by
Django's permission checks and must go through the application. The same applies
to `/static/`, which WhiteNoise serves with cache headers.

### 6. Keycloak

Keycloak is an external service in this layout. Install it with its own
database and TLS, for example:

```bash
docker run -d --name keycloak \
  -p 127.0.0.1:8080:8080 \
  -e KC_DB=postgres \
  -e KC_DB_URL=jdbc:postgresql://db-host:5432/keycloak \
  -e KC_DB_USERNAME=keycloak \
  -e KC_DB_PASSWORD=<password> \
  -e KC_HOSTNAME=https://auth.example.org \
  -e KC_PROXY_HEADERS=xforwarded \
  -e KC_HTTP_ENABLED=true \
  -e KC_BOOTSTRAP_ADMIN_USERNAME=admin \
  -e KC_BOOTSTRAP_ADMIN_PASSWORD=<password> \
  quay.io/keycloak/keycloak:26.8.2 start
```

Put the same kind of TLS proxy in front of `127.0.0.1:8080`.

Create a **production** realm (do not import the development realm from
`keycloak/realm-teknofest.json`: it allows HTTP, contains test users and no
brute-force protection):

- realm `teknofest`;
- confidential client `teknofest-web` with redirect
  `https://teknofest.example.org/accounts/oidc/callback/` and post-logout
  redirect `https://teknofest.example.org/*`;
- group `jury` plus the “Group Membership” mapper (`groups`, short path);
- users are created in Keycloak, not in Django.

The issuer configured in Django must match the browser-visible URL exactly
(`https://auth.example.org/realms/teknofest`).

## Option B — containers

### 1. Image

Every push builds and publishes the image with
`.github/workflows/container.yml`:

- `main` and any branch push → `ghcr.io/<owner>/<repo>:<branch>`, `:sha-<short>`;
- `main` additionally gets `:latest`;
- tags such as `v1.2.3` get `:1.2.3` and `:1.2`;
- pull requests build only, nothing is pushed.

The Dockerfile lives in `deploy/Dockerfile`; the build context is the
repository root. To build the image locally instead of pulling it:

```bash
docker build -f deploy/Dockerfile -t teknofest .
```

If the package is private, log the server in once:

```bash
echo "<token with read:packages>" | docker login ghcr.io -u <user> --password-stdin
```

### 2. Configure

```bash
git clone <repository> /srv/teknofest
cd /srv/teknofest
```

Create a git-ignored `deploy/.env`:

```env
DJANGO_SECRET_KEY=<64-character random string>
DJANGO_DEBUG=0
DJANGO_ALLOWED_HOSTS=teknofest.example.org
DJANGO_CSRF_TRUSTED_ORIGINS=https://teknofest.example.org
DJANGO_SECURE_PROXY_SSL=1
DJANGO_SECURE_COOKIES=1
OIDC_OP_ISSUER=https://auth.example.org/realms/teknofest
OIDC_RP_CLIENT_ID=teknofest-web
OIDC_RP_CLIENT_SECRET=<client secret>
KEYCLOAK_DB_PASSWORD=<database password>
KC_BOOTSTRAP_ADMIN_USERNAME=admin
KC_BOOTSTRAP_ADMIN_PASSWORD=<admin password>
KEYCLOAK_PUBLIC_URL=https://auth.example.org
```

The compose file lives in `deploy/`; compose loads `deploy/.env` automatically
for interpolation and as the application environment. Keep the file `0600`; never commit it.

### 3. Start

Run compose from the repository root; the file lives in `deploy/`:

```bash
docker compose -f deploy/compose.yaml pull
# or, to build the image locally first:
docker compose -f deploy/compose.yaml up -d --build
docker compose -f deploy/compose.yaml up -d
docker compose -f deploy/compose.yaml logs -f app
```

The entrypoint applies migrations, then starts Gunicorn. Both services listen
on `127.0.0.1` (`8000` app, `8080` Keycloak); publish them through a reverse
proxy with TLS:

```nginx
server {
    listen 443 ssl http2;
    server_name teknofest.example.org;

    client_max_body_size 25m;

    location / {
        proxy_pass http://127.0.0.1:8000;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }
}
```

and the same for `auth.example.org` → `http://127.0.0.1:8080`.

### 4. First administrator

```bash
docker compose -f deploy/compose.yaml exec app python teknofest/manage.py createsuperuser
```

This is the local `/admin/` account; applicants and jurors still log in through
Keycloak.

### 5. Keycloak realm

Create the production realm and client as described in Option A. The compose
service does not import the development realm on purpose. To reach the admin
console, forward the port over SSH instead of exposing it publicly:

```bash
ssh -L 8080:127.0.0.1:8080 user@server
# then open http://127.0.0.1:8080/admin/
```

### 6. Volumes and backups

| Volume | Content |
| --- | --- |
| `app-data` | SQLite database (`/data/db.sqlite3`) |
| `media` | applicant uploads |
| `keycloak-db` | Keycloak PostgreSQL data |

Back up the database and uploads; stop the app before copying SQLite, or use
`sqlite3 .backup`:

```bash
docker compose -f deploy/compose.yaml stop app
docker run --rm -v teknofest_app-data:/data -v "$PWD":/backup alpine \
  tar czf /backup/db-$(date +%F).tar.gz -C /data .
docker compose -f deploy/compose.yaml start app
docker run --rm -v teknofest_media:/media -v "$PWD":/backup alpine \
  tar czf /backup/media-$(date +%F).tar.gz -C /media .
```

### 7. Updating

```bash
cd /srv/teknofest
docker compose -f deploy/compose.yaml pull
docker compose -f deploy/compose.yaml up -d --remove-orphans
```

Pin `APP_IMAGE` to a version tag for reproducible deploys. With more than one
app replica, run migrations once instead of on every start:

```bash
docker compose -f deploy/compose.yaml run --rm app python teknofest/manage.py migrate
```

## Operational checks

```bash
curl -fsS https://teknofest.example.org/ >/dev/null && echo app ok
curl -fsS https://auth.example.org/realms/teknofest/.well-known/openid-configuration >/dev/null && echo keycloak ok
```

Then verify the full login: `/accounts/login/` → Keycloak → `/applications/`
(or `/jury/` for a juror), logout, and the local `/admin/` login.

## Security checklist

- `DJANGO_DEBUG=0`, strong `DJANGO_SECRET_KEY`, real client secret.
- HTTPS everywhere; `DJANGO_SECURE_PROXY_SSL=1` and `DJANGO_SECURE_COOKIES=1`
  behind the proxy.
- `/media/` proxied to Django, never aliased in the web server.
- `/admin/` restricted by network policy or VPN where possible; it uses local
  passwords.
- Keycloak admin console not exposed publicly; production realm with brute-force
  protection, verified e-mail and no test users.
- Backups of the SQLite database, uploads and Keycloak database tested
  regularly.
