# Deploy Momentum cloud sync

Use Python 3.12 and install the production dependencies into a fresh virtual environment with `python -m pip install --require-hashes --only-binary=:all: -r backend/requirements.txt` from the repository root. Run `python -m pip check` before starting the service. See [dependency security](DEPENDENCY_SECURITY.md) for lock maintenance and CI audits.

## Database startup and shutdown

The FastAPI lifespan opens one MongoDB client per application process. Startup checks the configured legacy owner, ensures the unique owner/task index, and completes any required legacy owner migration before accepting requests. REST routes share the collection for that lifespan. The process closes the client on shutdown and after startup errors. The [storage upgrade and rollback guide](STORAGE_UPGRADE_AND_ROLLBACK.md) describes the migration's replica-set and backup requirements.

In production, set explicit `MONGO_URL` and `MONGO_DATABASE` and configure at least one sync owner. The backend skips repository `.env` loading in this mode. Inject settings at process start through the deployment secret store. Use an authenticated MongoDB runtime account scoped to the sync database and a private network route with TLS. The account needs access to the `tasks` collection and needs to read and write `task_owner_migrations` when running a legacy owner migration. Test the account's permitted operations in staging. Keep backup, restore, infrastructure administration and sync credentials separate.

Route `GET /health/live` and `GET /health/ready` through TLS. The liveness check only confirms that FastAPI can respond. Readiness exercises an indexed read on the primary using the runtime database credential and returns HTTP 503 during startup or a database failure within a two-second application budget. Retain the existing `GET /` response for current clients. Configure readiness failures to withdraw traffic or page an operator. Restart the service on persistent process failure and investigate database outages independently. See [monitoring and alerting](MONITORING_AND_ALERTING.md).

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

```powershell
$env:MOMENTUM_ENVIRONMENT = 'production'
python backend/serve.py
```

```bash
MOMENTUM_ENVIRONMENT=production python backend/serve.py
```

The deployment entry point binds to loopback and fixes one worker, a concurrency limit of 512, a five-second idle keep-alive timeout, and a 30-second graceful shutdown deadline. Keep exactly one replica and use a stop-then-start deployment strategy. In systemd, start with `Restart=on-failure`, `RestartSec=5s` and `TimeoutStopSec=45s`, or configure equivalent settings in the host's supervisor. Set and test host CPU and memory limits against the measured staging workload. Route REST and WebSocket traffic to that process. The subscription manager holds owner-scoped connections in memory and has no cross-worker or cross-replica event delivery. The client treats notifications as refresh hints and uses an authenticated REST snapshot of the same account after reconnecting. Pending writes are reconciled against that snapshot and keep their identity and revision guards.

Configure the proxy to cap bodies at 16 MiB and apply connection and request-rate limits appropriate to the deployment. In staging, start with a two-second upstream connection timeout, a 15-second REST response timeout and at least 60 seconds of WebSocket idle time. Check the largest supported snapshot and proxy WebSocket keepalive behavior before carrying those values to production. The app additionally limits incoming WebSocket messages to 4 KiB, pending handshakes to 32, authenticated sockets to 256 per worker and 16 per owner, and initial authentication to five seconds. An unresponsive recipient has a bounded send and close time and is removed from the active connections. Keep authorization headers, query strings, WebSocket frames, and request bodies out of proxy logs and telemetry.

The pinned Uvicorn release deprecates the `websockets` transport that provides the configured four-message incoming queue. Verify equivalent queue limits, message-size enforcement, keepalive and reconnect behavior before adopting another transport. [Uvicorn protocol settings](https://uvicorn.dev/settings/#implementation)

## Credentials and rollout

Set `MOMENTUM_SYNC_TOKEN_DIGESTS` through the deployment secret store. Store one digest for each account's randomly generated sync token. Optionally set `MOMENTUM_SYNC_TOKEN_EXPIRATIONS` to a JSON object mapping configured owner IDs to UTC ISO 8601 timestamps. An owner without an expiry retains the prior token lifetime. To revoke a credential, remove or replace its digest and restart the backend so existing WebSockets disconnect.

## Staging and promotion

1. Use the exact reviewed source SHA and the committed dependency locks. Inject staging credentials, an isolated MongoDB database and the staging HTTPS origins. Run staging with production-mode transport settings and a production-shaped single-replica deployment.
2. Verify liveness and readiness through the staging proxy. Confirm its graceful-drain, restart and request timeout settings. Inspect supervisor memory and CPU metrics during a representative workload. Record the tested workload and limits.
3. Restore a synthetic legacy fixture and exercise index creation and the owner migration on a replica set. Verify counts, ownership, document hashes and the unique owner/task index. Preserve pre-migration evidence and follow the [storage upgrade and rollback guide](STORAGE_UPGRADE_AND_ROLLBACK.md).
4. Confirm supported existing and candidate clients can authenticate, fetch the REST snapshot and maintain a WSS connection. Connect two synthetic accounts and verify isolation. Exercise reconnection with pending edits and compare server revisions and client state. Check expired credentials and denied browser origins.
5. Rehearse a loss of MongoDB connectivity and a restart in staging. Confirm liveness, readiness withdrawal, redacted logs, operator alert delivery and recovery. Retain the staging URL, candidate SHA, UTC timestamps and report checksums. Record the isolated [backup and restore rehearsal](DISASTER_RECOVERY.md).
6. Require explicit owner approval for the separate production deployment. Use the same reviewed source SHA and pinned dependencies, backed by the verified staging record. Repeat the read-only health and deployment verification through the production proxy after approval and watch errors and latency. Use the backend recovery procedure if a required check fails.

For the local sync journey, start the same test fixture used by CI. With a Flutter SDK whose tool cache is initialized, Windows can invoke the cached tools directly if its shell launcher stalls.

```powershell
python tool/ci/live_sync.py --flutter-sdk 'C:/development/flutter' --mongod 'C:/Program Files/MongoDB/Server/9.0/bin/mongod.exe' --results-dir ci-results/phase11/live-sync
python tool/ci/check_test_results.py flutter ci-results/phase11/live-sync/flutter.jsonl
```

```bash
python tool/ci/live_sync.py --mongod "$(command -v mongod)" --results-dir ci-results/phase11/live-sync
python tool/ci/check_test_results.py flutter ci-results/phase11/live-sync/flutter.jsonl
```
