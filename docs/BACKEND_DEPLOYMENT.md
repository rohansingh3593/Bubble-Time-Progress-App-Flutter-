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

Set `MOMENTUM_SYNC_TOKEN_DIGESTS` through the deployment secret store. Store one digest for each account's randomly generated sync token. In production, include every configured owner in `MOMENTUM_SYNC_TOKEN_EXPIRATIONS`, a JSON object keyed by owner ID. Use explicit timezone offsets in ISO 8601 timestamps. The service normalizes them to UTC, reports the expiry from `/sync/session`, and denies authentication at or after the expiry instant. Development and testing retain support for expiry-free synthetic credentials. To rotate a token, revoke the old digest, distribute the replacement through the approved credential channel, update the digest and expiry together, and restart the service. Keep the owner ID unchanged to preserve access to that owner's tasks and pending local edits.

Before upgrading an existing deployment, inventory configured owners and provision expiry settings for their current credentials, or arrange owner-approved re-enrollment. To give existing owners time to migrate, the deployment owner can set `MOMENTUM_SYNC_LEGACY_UNTIL` to a single absolute, timezone-aware deadline at most 30 days ahead. Only owners with no configured expiry receive that deadline. Explicitly expired credentials stay expired. The deadline survives restarts and applies to REST and WebSocket authentication. Record the approval and planned cutover in the deployment record, replace remaining legacy credentials before the deadline, then remove the transition setting. A production deployment with missing expirations and no transition setting fails startup with a configuration error.

Set `MOMENTUM_SYNC_REVOCATIONS_FILE` to the absolute path of a regular file on local storage. Initialize it to a JSON array, which can be empty. The app needs read access, and the deployment operator needs permission to atomically replace it. Keep the directory writable only by deployment operators and save the complete list of revoked lowercase SHA-256 token digests. To revoke a token without restarting, write the complete updated list to a temporary file in the same directory and atomically replace the configured file. Use `os.replace(incoming, current)` from Python 3.12 on Linux or Windows. Keep the file under 256 KiB and retain a revoked digest until it is no longer configured anywhere, including deployment rollback settings. Keep token values out of the file, filenames, logs and shell history.

The production service refreshes cached revocations at least once per second when checking credentials. Active WebSockets revalidate at least once per additional second while idle, with up to two seconds for the close operation. Allow five seconds for revocation to take effect across REST and WebSocket authorization on the supported single worker with responsive local storage. A missing, unreadable or malformed revocation file denies credentials after the one-second cache window and blocks production startup. Verify an owner-scoped read, a write denial and an idle WebSocket close with a staging credential before rolling out.

A task write already submitted to MongoDB may still finish. The service checks current authorization before each new operation and before returning a task mutation response. The originating session can receive a sanitized HTTP 401 after its write commits. If MongoDB cannot complete the follow-up read and the originating credential is still valid, the service returns a sanitized task-storage error. In either case the write remains committed and currently authorized subscribers can still receive its event. Once the session and storage are available, reconcile against the account snapshot using the same task identity before retrying. Stable task IDs and revision checks preserve committed work and prevent duplicate task creation.

On Android, a user disconnect blocks automatic credential restoration before the app attempts secure deletion. Settings reports whether disconnect persistence or cleanup needs a retry. Reconnection requires an explicit token entry. A saved session can resume automatically only after authorization and successful secure storage of the replacement token. Disconnect preserves the local account binding and tasks, journals, attachments, preferences, rewards and pending offline edits.

## Task snapshot limits and compatibility

New clients ask for `task_snapshot=true` at `/sync/session`. When the session advertises version 2, the application reads `/sync/v2/task-snapshot` sequentially. An initial request can set `page_size`. Later requests send the returned opaque cursor. Every page identifies the authenticated owner, snapshot, revision, page number, offset and total. The last page has `complete: true` and a null cursor.

The service pages by ascending `task_id` using the existing unique `(user_id, task_id)` index with MongoDB's default binary collation. Cursors bind the owner, revision and position and expire five minutes after the first request. A write for that owner invalidates concurrent snapshots. The client retries the complete pull up to twice on HTTP 409. The backend needs a single application worker with all task writes through the sync API. Stop the worker before making administrative writes directly to the task collection. Restarting the worker invalidates outstanding cursors. [MongoDB compound indexes](https://www.mongodb.com/docs/manual/core/indexes/index-types/index-compound/)

| Setting | Default | Allowed values |
|---|---:|---:|
| `MOMENTUM_SNAPSHOT_PAGE_ROWS` | 200, capped by the configured maximum | 1 to the configured maximum |
| `MOMENTUM_SNAPSHOT_MAX_PAGE_ROWS` | 500 | 1 to 500 |
| `MOMENTUM_SNAPSHOT_PAGE_BYTES` | 524,288 | 8,192 to 524,288 |
| `MOMENTUM_LEGACY_SNAPSHOT_BYTES` | 8,388,608 | 8,192 to 8,388,608 |

The service enforces page limits on uncompressed JSON and reserves space for its metadata and cursor. A snapshot with more than 150,000 records, or a single record that exceeds the page budget, returns HTTP 413. Legacy clients keep the existing list and complete-snapshot response shapes under the legacy byte limit and receive HTTP 413 if their full snapshot exceeds it. Deploy the paginated client before enabling sync for accounts over that limit. Upgraded clients use the bounded legacy read against supported servers that do not advertise pagination.

The app validates the complete sequence before applying remote changes. Incoming payloads use a temporary Hive box with a 256 MiB serialized-payload budget. Identity and reconciliation indexes grow with the number of records up to the snapshot limit. The app removes the staging box after each pull and discards incomplete staging on startup. Once a complete snapshot has been validated, per-task move recovery and the saved account mapping allow a fresh pull to reconcile an interrupted local apply. Pending offline work remains in the main database under its original account.

### Recover an oversized historical task

Task creates and updates must fit in a snapshot page. The service checks the full candidate document, including unchanged fields, assigned record ID and revision, using the same UTF-8 JSON serialization as pagination and allowing for the page envelope and continuation cursor. A size rejection returns HTTP 413 before the write. The client keeps the pending edit and can retry after the owner shortens the task. Review historical records before lowering the page byte limit.

If a paginated pull stops with HTTP 413 and `X-Momentum-Task-Recovery`, keep the client’s locally saved tasks and capture the opaque reference. The same account can use it to download one original task from `/sync/v2/task-recovery?record=<reference>` over HTTPS. The export is a single BSON document, limited to 16 MiB, and is served with `Cache-Control: no-store`. A different account receives HTTP 404. [MongoDB BSON size limit](https://www.mongodb.com/docs/manual/reference/limits/#bson-documents)

Set `MOMENTUM_SYNC_URL` to the approved HTTPS backend origin, `MOMENTUM_TASK_RECOVERY_REF` to the reference and `MOMENTUM_SYNC_TOKEN` securely in the current session. Run the export in a new directory accessible only to the owner or approved operator. Keep the BSON archive under your approved data-retention policy. It contains the complete original task. The JSON made by `bsondump` is for review. [MongoDB BSON inspection](https://www.mongodb.com/docs/database-tools/bsondump/)

```powershell
$record = [Uri]::EscapeDataString($env:MOMENTUM_TASK_RECOVERY_REF)
$headers = @{ Authorization = "Bearer $env:MOMENTUM_SYNC_TOKEN" }
Invoke-WebRequest -ErrorAction Stop -UseBasicParsing -Headers $headers `
  -Uri "$env:MOMENTUM_SYNC_URL/sync/v2/task-recovery?record=$record" -OutFile task-backup.bson
bsondump --pretty --outFile task-review.json task-backup.bson
```

```bash
umask 077
printf 'header = "Authorization: Bearer %s"\n' "$MOMENTUM_SYNC_TOKEN" |
  curl --fail --silent --show-error --config - --get \
    --data-urlencode "record=$MOMENTUM_TASK_RECOVERY_REF" \
    --output task-backup.bson "$MOMENTUM_SYNC_URL/sync/v2/task-recovery" &&
  bsondump --pretty --outFile task-review.json task-backup.bson
```

1. Confirm the archive can be read and the task ID and owner match the affected account. Retain the original archive before making changes.
2. Have the owner review and explicitly approve the field-level correction. Use the same account to submit the approved JSON patch with `PUT /tasks/{task_id}/revision`. URL-encode the task ID and pass the archive’s `updated_at` as `expected_updated_at` and `_id` as `expected_record_id`. For a BSON `ObjectId`, use the hexadecimal value. Pass an explicitly empty `expected_updated_at` only when the historical revision is absent or null. If the API returns HTTP 409, obtain a fresh archive and repeat the review before sending a new correction.
3. Compare the returned task with the approved correction and check that the task identity and unaffected fields were retained. Restart pagination from the first page and verify `complete: true`. If another record blocks the snapshot, recover it individually.

If HTTP 413 has no record reference, check whether the legacy client needs pagination, the account exceeds the snapshot row limit, or a historical identifier is outside the API’s recovery range. Administrator-assisted recovery is required for an export the API cannot serve, an immutable task ID too long for pagination, a string `_id` that looks like an `ObjectId`, or a stored empty-string revision. Other unsupported identifier or revision types also require administrator-assisted recovery. Keep the incomplete snapshot non-authoritative and record the specific blocker for the approved storage recovery procedure. [Storage upgrade and rollback](STORAGE_UPGRADE_AND_ROLLBACK.md)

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
