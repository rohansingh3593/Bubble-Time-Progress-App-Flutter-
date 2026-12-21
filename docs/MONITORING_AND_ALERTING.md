# Momentum monitoring and alerting

Configure staging and production monitoring separately. Use the service supervisor and reverse proxy for operating-system metrics and aggregate traffic. Set `MOMENTUM_OBSERVABILITY_LOGS=true` to enable structured HTTP completion and WebSocket connection events from the backend. The production entry point sends process logs to standard error, disables Uvicorn access logs and filters its informational WebSocket handshake logs. Configure the collector to parse the JSON message. Start with a short staging run to size log volume before enabling it in production.

| Signal | Source | Proposed alert |
| --- | --- | --- |
| Process restarts, startup and migration failures | Supervisor and backend `startup.database.index` or `startup.database.migrate` events | Any failed production startup or migration |
| Availability and database connectivity | HTTPS `/health/live`, `/health/ready` and `storage.readiness` transitions | Three consecutive failed 30-second checks |
| Request rate, error rate and latency | Proxy counters and optional `http.request` events with operation, status and duration | Investigate sustained 5xx rates above 1% or latency above the staging budget |
| Socket health | WSS synthetic auth and ping check, optional `sync.socket.connected` and `sync.socket.disconnected` counts, broadcast failures | Alert on a failed synthetic reconnect and investigate a rising broadcast failure rate |
| Resource pressure | Supervisor CPU, memory, restart and disk metrics | Investigate sustained pressure or a resource limit event |
| Backup and restore | Backup provider and recovery drill receipt | Page when a scheduled backup misses its window or a restore check fails |
| App startup, storage, sync and native failures | `momentum.recovery` diagnostics including `storage.flush`, `runtime.memory_pressure` and `magic.native.inference`, reviewed crash reports and device QA | Investigate any fatal failure during qualification, recurring recovery events, memory pressure or repeated inference failures |

Use redacted structured events and trusted server-generated request IDs. Avoid request bodies, query strings, raw paths, user IDs, filenames, tokens, MongoDB connection strings, journal or task content, and WebSocket frames in access logs or crash uploads. Restrict logs to on-call personnel. Start with 14 days for operational logs and review retention with the deployment owner. An external mobile crash or session collector still needs an approved privacy configuration, delivery verification and opt-in or disclosure as appropriate. Local app logs do not provide a session denominator or fleet-wide memory history.

The operational objectives are 99.9% monthly backend availability, at least 99.5% crash-free sessions, zero unexpected upgrade data loss, zero unhandled critical errors during qualification, 100% successful controlled restores, and alert detection within five minutes. The owner should approve these objectives after collecting staging baselines. Availability and crash-free rates require observations over time.

When readiness fails, correlate the probe and `storage.readiness` request ID, check the supervisor and database health, and confirm that the alert reaches the assigned responder. During a staging drill, interrupt the disposable MongoDB connection, verify ready returns 503 while live returns 200, restore the connection and confirm ready returns 200. Record the beginning, alert delivery, responder acknowledgment and recovery timestamps. Test backup failure alerting using an isolated test job.

Local regression tests exercised an unavailable database, denied storage permissions, a bounded readiness timeout, recovery, privacy-safe HTTP and socket observations, and redacted database errors. The off-host collector, operator alert delivery, sustained crash rate, hosting resource dashboard and backup service were unavailable for this qualification run.
