# TagTrail Self-Hosted (Single-User Daemon)

A lightweight, single-user Docker / Python 3.12 daemon that runs TagTrail's existing Google Find Hub and Apple Find My workers 24/7 so your trackers, Android phones, iPhones, and AirTags keep recording trails even when your Mac sleeps.

> **Not a multi-user hosted SaaS.** Keep this strictly private for your own accounts, bound to `127.0.0.1` and fronted by **Tailscale**, **WireGuard**, or an authenticated TLS reverse proxy.

## Features

- **Zero extra runtime dependencies:** Uses Python 3.12 stdlib `ThreadingHTTPServer` + `sqlite3` WAL + `cryptography` AES-256-GCM (`0600` credential files inside `0700` `/data`).
- **Multi-network:** Google Find Hub trackers + Android phones (import `secrets.json`), Apple iPhone/iPad/Mac/Watch/AirPods (iCloud + inline 2FA), and official AirTags (import your own `.plist`/`.json` keyfile).
- **Survey Atlas Web UI (zero Node build step):** Light/dark responsive map with interactive pan/zoom, recency trail polyline, accuracy rings, history window switcher (`1h`/`24h`/`7d`/`All`), Locate Now, Play/Stop Sound, and formula-sanitized CSV export.
- **Optional webhook movement alerts:** Set `TAGTRAIL_WEBHOOK_URL` (e.g. `ntfy`, Home Assistant) to receive JSON POST notifications when a device moves past `TAGTRAIL_MOVEMENT_THRESHOLD_METERS`.

## Quickstart with Docker / Colima

```sh
cd self-host
docker compose up -d --build
# Read the auto-generated access token if you did not set TAGTRAIL_ACCESS_TOKEN:
docker compose exec tagtrail cat /data/.access-token
```

Then open `http://127.0.0.1:8787` (or expose privately with `tailscale serve https / http://127.0.0.1:8787`).

## Running locally without Docker (reusing `worker/.venv`)

```sh
TAGTRAIL_DATA_DIR="$PWD/tagtrail-data" \
TAGTRAIL_ACCESS_TOKEN="replace-with-strong-token" \
worker/.venv/bin/python self-host/server.py
```

## Security notes

- All `/api/*` endpoints require a valid `HttpOnly; SameSite=Strict` session cookie (via `POST /api/login`), `Authorization: Bearer <token>`, or `X-TagTrail-Token`.
- Token checks use `hmac.compare_digest`.
- Credentials stay encrypted at rest (`AES-256-GCM`, `0600`) inside `TAGTRAIL_DATA_DIR` (`0700`). Back up `/data` privately or enable disk encryption.
- Google `secrets.json` export is used for headless login; Apple ID passwords are passed once during login/2FA and never persisted.
- AirTag cloud Play Sound / Stop Sound and Apple Stop Sound are unsupported by Apple's APIs.
- Unofficial Google/Apple APIs may change or require periodic re-authentication.

## Tests

```sh
worker/.venv/bin/python -m unittest discover -s self-host/tests -v
node --test self-host/tests/ui.test.cjs
node --check self-host/static/app.js
```
