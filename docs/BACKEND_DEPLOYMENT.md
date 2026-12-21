# Deploy Momentum cloud sync

Use Python 3.12 and install the production dependencies into a fresh virtual environment with `python -m pip install --require-hashes --only-binary=:all: -r backend/requirements.txt` from the repository root. Run `python -m pip check` before starting the service. See [dependency security](DEPENDENCY_SECURITY.md) for lock maintenance and CI audits.

## Database startup and shutdown

The FastAPI lifespan opens one MongoDB client per application process. Startup checks the configured legacy owner, ensures the unique owner/task index, and completes any required legacy owner migration before accepting requests. REST routes share the collection for that lifespan. The process closes the client on shutdown and after startup errors. The [storage upgrade and rollback guide](STORAGE_UPGRADE_AND_ROLLBACK.md) describes the migration's replica-set and backup requirements.

Replacing Motor with PyMongo Async requires a separate compatibility change. Verify startup and shutdown across event loops, transaction retries and rollback on a replica set, concurrent ownership migrations, and owner-scoped REST and socket behavior. [Motor support dates](https://motor.readthedocs.io/en/stable/) · [PyMongo Async migration guide](https://www.mongodb.com/docs/languages/python/pymongo-driver/current/reference/migration/)

## Browser origins and transport

| Environment | `MOMENTUM_ENVIRONMENT` | Browser origins |
|---|---|---|
| Local development | `development` (the default) | `http://localhost:8080`, `http://127.0.0.1:8080`, and `http://[::1]:8080` |
| Isolated testing | `testing` | `http://app.test` |
| Production | `production` | Set `CORS_ALLOWED_ORIGINS` to the exact comma-separated HTTPS origins of the web application. Startup fails if the list is missing or invalid. |

`CORS_ALLOWED_ORIGINS` overrides the defaults. Supply only the scheme, host and optional port. Include the web application's own origin for same-origin deployments that send an `Origin` header. In development, use a fixed browser port such as `flutter run -d chrome --web-port 8080`, or add the exact origin for a different port. Android and Windows synchronization works with requests that omit the browser-specific `Origin` header. Every task and WebSocket operation still requires a valid account credential.

Set `MOMENTUM_ENVIRONMENT=production` in the deployment environment before starting Uvicorn. The application requires HTTPS for REST and WSS for WebSocket in that mode. Configure Flutter's production build with `MOMENTUM_CLOUD_SYNC_ENABLED=true`, an HTTPS `MOMENTUM_API_BASE_URL`, and its WSS `MOMENTUM_WS_URL`. Set a route that accepts the WebSocket upgrade directly. Both sync transports reject redirects.

With a TLS reverse proxy on the same host, expose the proxy only and bind Uvicorn to loopback. Configure the proxy to overwrite forwarding headers from clients using the actual scheme at the proxy and preserve the browser's `Origin` header. Set the Uvicorn trust list to the exact proxy address and restrict access to the upstream. Route health checks through TLS. For a proxy on a separate host, apply upstream network access restrictions and configure that proxy's exact address. For direct Uvicorn TLS, supply its certificate and key and use `--no-proxy-headers`. See the [Uvicorn settings](https://github.com/Kludex/uvicorn/blob/main/docs/settings.md).

```bash
cd backend
python -m uvicorn main:app --host 127.0.0.1 --port 8000 \
  --proxy-headers --forwarded-allow-ips 127.0.0.1 --workers 1 \
  --ws websockets --ws-max-size 4096 --ws-max-queue 4 \
  --ws-ping-interval 20 --ws-ping-timeout 20 \
  --ws-per-message-deflate false --no-access-log
```

Run exactly one application process per deployment with one worker and one replica. Route both REST and WebSocket traffic to that process. The subscription manager holds owner-scoped connections in memory and has no cross-worker or cross-replica event delivery. The client treats notifications as refresh hints and uses an authenticated REST snapshot of the same account after reconnecting. Pending writes are reconciled against that snapshot and keep their existing identity and revision guards.

Configure the proxy to cap bodies at 16 MiB and apply connection and request-rate limits appropriate to the deployment. The app additionally limits incoming WebSocket messages to 4 KiB, pending handshakes to 32, authenticated sockets to 256 per worker and 16 per owner, and initial authentication to five seconds. An unresponsive recipient has a bounded send and close time and is removed from the active connections. Keep authorization headers, query strings, WebSocket frames, and request bodies out of proxy logs and telemetry.

The pinned Uvicorn release deprecates the `websockets` transport that provides the configured four-message incoming queue. Verify equivalent queue limits, message-size enforcement, keepalive and reconnect behavior before adopting another transport. [Uvicorn protocol settings](https://uvicorn.dev/settings/#implementation)

## Credentials and rollout

Set `MOMENTUM_SYNC_TOKEN_DIGESTS` through the deployment secret store. Store one digest for each account's randomly generated sync token. Optionally set `MOMENTUM_SYNC_TOKEN_EXPIRATIONS` to a JSON object mapping configured owner IDs to UTC ISO 8601 timestamps. An owner without an expiry retains the prior token lifetime. To revoke a credential, remove or replace its digest and restart the backend so existing WebSockets disconnect.

Deploy the backend with the approved web origins and TLS ingress in place. On staging, confirm an authorized browser, Android, and Windows client can connect, complete a sync, and reconnect with pending offline changes. Verify that rejected origins and expired sessions fail without emitting credential material. Confirm a second synthetic account sees only its own records. Follow the [storage upgrade and rollback guide](STORAGE_UPGRADE_AND_ROLLBACK.md) for legacy owner migration.
