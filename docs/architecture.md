# Momentum technical architecture

Voice task extraction uses the pure-Dart chrono_dart package for bounded calendar
phrases alongside local Hindi/Hinglish command rules. No additional inference
model or service is needed. Extracted fields and interpretation notes enter the
existing review form; only explicit Save writes to Hive.

Voice recording feedback: the existing local PCM stream also supplies a normalized
sound level through `VoiceCapture.level`. A bounded UI-only history draws the live
waveform. No separate microphone, service or network connection is introduced.

Current direction (2026-10-28): fully offline voice-to-task creation and edit/completion commands on Android and Windows, with Hindi, English and mixed speech. No external inference API dependency. The earlier hosted-provider AI plan is superseded by this constraint. See [offline voice implementation and validation](OFFLINE_VOICE.md).

Implementation update (2026-10-28): immutable task/step IDs, Hive schema-v3 step migration, and exact positive-minute handling are now implemented. The AI tools and focus-session feature remain planned. See [verified foundation changes](details.md#j-implemented-foundations).

Assessment: 2026-10-28. Current means confirmed in the working tree, not verified
on every platform. Proposed means planned, not implemented. The user has specified
seven AI/focus tools; the local-first foundation below is extended by the AI section
at the end and [PRD.md](PRD.md)'s A1-A7/AX requirements.

## Current system and boundaries

```mermaid
flowchart LR
  user["User"] --> ui["Flutter screens and dialogs"]
  ui --> hiveService["HiveService"]
  hiveService --> migration["Hive schema migration"]
  hiveService --> calculator["Productivity scoring"]
  hiveService --> hiveBox["Local tasksBox"]
  hiveBox --> listeners["Hive listenables"]
  listeners --> ui
  hiveService -->|"Optional task REST writes and reads"| apiClient["ApiClient"]
  apiClient --> fastApi["FastAPI task routes"]
  fastApi --> motor["Motor client"]
  motor --> mongo["MongoDB tasks"]
  fastApi --> wsManager["In-process WebSocketManager"]
  wsManager --> syncService["SyncService"]
  syncService -->|"Refresh hints"| hiveService
```

Local operation is the default. Builds that enable `MOMENTUM_CLOUD_SYNC_ENABLED`
can opt into account-scoped sync with an authenticated connection. Pending
mutations are stored in Hive and retried after reconnecting.

| Boundary | Current responsibility and evidence |
| --- | --- |
| App startup | `lib/main.dart` initializes Flutter and Hive. `HiveService.init` registers adapters, guards and opens the box, and completes startup recovery before rendering application data. |
| UI | Screens own navigation, focus and widget controllers. Day, Week, Month and Year delegate task editor dispatch to `calendar_task_editor.dart`. Week, Month and Year use `calendar_task_counts.dart` for period summaries. |
| Local application service | `HiveService` owns the open box, Hive listenables, write queues, recurrence, domain writes and sync orchestration. `hive_schema_migration.dart` receives the already-open box and owns the schema upgrade procedure. |
| Derived productivity | `productivity_calculator.dart` scores the task occurrences and followed instructions selected by `HiveService`. `routine_schedule.dart` interprets persisted schedule markers. Hive owns the snapshot and Journey writes. |
| Wire boundary | `ApiClient` handles REST payloads. `cloud_snapshot.dart` validates remote rows against live local identities and pending intents inside the task queue before Hive applies them. |
| Socket boundary | `SyncService` owns socket transport and subscriptions. `HiveService` coordinates session generation, debounce, retries and cancellation. |
| Backend | FastAPI routes in `main.py` coordinate authentication, Pydantic payloads, database writes and notifications. `task_schedule.py` validates and normalizes schedule fields. `task_owner_migration.py` handles legacy MongoDB ownership migration. |
| Backend resources | The FastAPI lifespan opens a Motor client through `database.py`, prepares indexes and migrations before serving requests, and closes the client on shutdown or failed startup. `websocket_manager.py` owns account-scoped sockets in process memory. |

Detailed inventory, configuration, endpoints and observations live in
[details.md](details.md), which is the evidence reference rather than another
proposed folder tree. Do not split the existing Flutter client by platform.

## Current data and execution model

Hive opens `Box<List>('tasksBox')`. Civil-date keys index lists of Task records,
and reserved `__...` keys hold settings, other domain lists and recovery intents.
The box schema marker is version 5. Task uses adapter type ID 0 and fields 0–20.
TaskStep uses adapter type ID 1 and fields 0–9. Existing keys, field numbers and
positional list layouts are persistence contracts. Migration guards and backs up
the source before rewriting legacy records. It flushes the new version marker
after identity repair and compaction.

Task descriptions retain schedule markers and the original legacy phase text.
Typed steps are authoritative when present; the shared parser handles legacy records.
The editor saves structured steps and ordinary description text separately.
Daily Journal is synthesized from journal state rather than stored as an ordinary
task. Productivity snapshots and automatic journey entries derive from local data.
Reward goals and ledger entries live locally; no payment API exists.

A local task write submits bucket changes, pending mutation records and
dirty-productivity markers in one Hive `putAll`. It schedules sync after the
write completes. Date moves persist a replayable intent so a restart can finish
the move. Productivity refresh commits a snapshot before updating its Journey
entry and removing the dirty marker. Hive listenables refresh screens after the
same box writes.

WebSocket notifications prompt an authenticated REST pull. The cloud queue
serializes pull, conflict recording, pending writes and a confirmatory pull
when a write was sent. The task write queue protects snapshot validation
and local application against concurrent edits. A malformed or
partial snapshot cannot authorize absence-based deletion. Pending edits
retain local fields, and deletions and accepted conflict decisions use
the reviewed remote revision and record ID. The [upgrade and rollback guide](STORAGE_UPGRADE_AND_ROLLBACK.md) describes recovery procedures.

MongoDB has one implemented domain collection, `tasks`, with a unique compound
index `(user_id, task_id)` created at startup. No SQL tables, ORM, Alembic migrations,
users collection, scheduler service, or server-side reward calculation is present.
The backend assigns `updated_at`. Conditional writes match it together with
the document record ID and the authenticated owner.

## API, identity and integrations

REST exposes health, `/sync/session`, task collection and record routes, and
revision-guarded task update and deletion routes. REST requests authenticate
with a bearer credential. WebSocket `/ws` authenticates its first message and
routes notifications to sockets for the same verified account. Task state is
reconciled over REST.

Server credentials determine ownership. A local profile controls presentation.
Production requires HTTPS and WSS and a configured list of allowed browser
origins. Keep the REST and WebSocket routes on the same backend worker for
the in-process notification manager. [Backend deployment](BACKEND_DEPLOYMENT.md)

`image_picker` acquires local media, and the durable image store and recovery
export manage portable attachment copies. Local fonts use the existing assets
and `google_fonts` integration. Each deployment configures its own sync
endpoints and credentials.

## Technology decisions and costs

| Decision | Selected approach / reason | Cost, learning and simpler option |
| --- | --- | --- |
| Client | Retain Flutter/Dart and existing views | Existing investment dominates; Dart is a learning requirement despite Python familiarity. A Python frontend rewrite has no demonstrated benefit. |
| State | Retain Hive listeners and local widget state | No new package or operational cost. Introduce only small seams for storage/clock tests; no blanket Provider/Riverpod/BLoC migration. |
| Local database | Retain Hive 2.x and append-compatible migration | Existing user data and historical fixtures define the storage contract. Native and browser recovery rely on verified snapshots. |
| HTTP/socket | Retain http and web_socket_channel | The existing client owns timeouts, retry policy and socket lifecycle. |
| Backend | Retain FastAPI and Pydantic | Lifespan and explicit route dependencies expose database ownership for tests. |
| Server data | Retain MongoDB and plan Motor-to-PyMongo Async migration | A driver change needs coverage for connection ownership, contention and transactions. |
| Tests | Retain Flutter tests and pytest with Starlette TestClient | Backend integration includes both standalone and replica-set MongoDB. Flutter storage tests use synthetic data and per-run isolated stores. |
| Deployment | Native local pilot first; single backend process for later controlled sync | No Kubernetes, Kafka, Redis or multi-service platform. Single process is an explicit WS fan-out limit. |

Motor's upstream notice places it in critical-fix-only support after 2026-05-14,
with final support ending 2027-05-14. This justifies a focused driver migration if
the backend is developed, not replacement of the whole stack. [Upstream notice](https://github.com/mongodb/motor)
and [migration guide](https://www.mongodb.com/docs/languages/python/pymongo-driver/current/reference/migration/).

## Proposed local MVP architecture

Keep the same components. F1/F3 already have immutable task IDs; still add a small recoverable
date-move record inside existing Hive storage. A task ID identifies a stored
occurrence; recurring-series matching remains a separate existing rule. Migrate
without deleting user records and serialize local read-modify-write operations.
F2/F4 test and preserve view/domain behavior. F5 makes local failures visible and
keeps startup independent of optional task networking. No new external service,
database, runtime package, or generic repository abstraction is required.

See [design.md](design.md) for method-level behavior, file mapping, recovery and
tests. The six documents do not modify the application themselves.

## Error handling, monitoring and testing

Current backend uses HTTPException for invalid schedule/absent tasks, with otherwise
default framework errors. Socket failures are swallowed/disconnected; sends are
sequential. Client cloud failures use debugPrint. There is no durable retry queue,
structured observability pipeline, health dependency check, or managed alerting.
GET `/` is a process response, not continuous MongoDB readiness.

P0 needs actionable local-save errors and no private payload logging, plus storage
round-trip, migration, recurrence/reward, UI and offline smoke tests. Later backend
work should log operation, status, duration and request ID; avoid payloads and
credentials, use bounded retries only for transient errors, and expose readiness
without leaking topology. Tests must use isolated data. Detailed scenarios and
actual verification status are in design.md and details.md.

## Deployment and future architecture

Platform runners exist for Android, iOS, Windows, Linux, macOS and web. Their
presence is not verification of release support. Android release currently uses
debug signing; its main manifest does not declare INTERNET. macOS release sandbox
entitlements do not include outgoing network access. Several media widgets use
dart:io/File. Verify each target instead of declaring universal support.

P0 distributes a tested Windows build and Android pilot package, with explicit
data backup/restore and no hosted API. iOS requires a Mac/signing; web/media and
macOS networking are later platform work. No CI pipeline, container, Kubernetes,
cloud IaC, or deployment manifest was found in relevant source.

S1 adds durable pending mutations, stable remote identity, conflict versions,
deletion recovery and a serialized sync coordinator in the existing services.
S2 adds verified authentication for REST and sockets, account-isolated local state,
TLS, explicit CORS, credential management, backup/restore and deployment checks.
Use one Uvicorn worker initially because connection lists are process-local; add a
shared broadcast mechanism only when multiple workers become a measured need.
Do not add server collections for every existing local domain before its sync
requirements and privacy boundaries are defined.

## Proposed AI extension: separate assistance from task synchronization

Explicit user constraint: no Goblin Tools dependency, API calls, scraping, embedded
website or reused code/assets/branding. The features are independently implemented
in Momentum. The model provider below means a separately chosen AI provider or
locally hosted model, never Goblin Tools.

Reuse the Flutter app, Hive and FastAPI. Add one stateless request/response path:

```text
Task actions / shared AI Tools screen
  -> AiClient (Flutter HTTP)
  -> FastAPI /ai/assist (authentication, limits, schema validation)
  -> AiService (operation-specific instructions and output validation)
  -> one configured model provider
  -> editable preview
  -> explicit user Apply -> HiveService -> existing progress views
```

Focus sessions and next-step ordering run locally; neither needs a model call per
tick. The provider cannot mutate Hive, complete tasks, award rewards or send messages.
Use six distinct typed AI operations behind one endpoint: breakdown, estimate,
rewrite, tone, explain, decide. Focus composes ordinary app behavior with optional
breakdown/estimate actions. Each operation has its own small schema/instructions;
shared transport, limits and error mapping prevent duplication.

One provider/model is enough for the pilot. Select it using structured-output
support, latency, reviewed task quality, retention terms and measured cost. Pin the
chosen SDK/model after evaluation; do not build a provider marketplace or automatic
multi-provider fallback. A local model is a later deployment option if measured
privacy/offline requirements justify hardware and maintenance effort.

Critical repository integration: backend/main.py currently imports MongoDB and
creates an index during startup. AI-only service operation must not depend on a
working task-sync database. Introduce explicit TASK_SYNC_ENABLED configuration:
preserve the current true default for existing sync development, but launch AI-only
mode with false. In that mode, avoid database initialization entirely, skip its
startup hook and make task/WS routes fail closed as disabled. Test both modes.
MOMENTUM_AI_ENABLED is separate from MOMENTUM_CLOUD_SYNC_ENABLED on Flutter.
Manage conditional startup/shutdown together through FastAPI lifespan when making
this change; do not retain a competing startup handler that unconditionally touches
MongoDB. [FastAPI lifespan guidance](https://fastapi.tiangolo.com/advanced/events/).

The first desktop spike binds to loopback and uses synthetic inputs. Before mobile
or hosted exposure, authenticate AI requests, enforce per-user/concurrency/spend
limits, and use HTTPS. Do not expose unprotected existing task routes alongside a
protected AI endpoint. This limited AI access gate is required now; it does not
require implementing full bidirectional task sync or all S2 account migrations.
Provider key, model ID, timeout and quotas live in server configuration. Only
request IDs, operation, usage and timing enter operational logs, not prompt bodies.

Persist accepted structured steps and a local focus checkpoint; do not store all
AI prompts/responses in MongoDB by default. Existing legacy phase descriptions
remain readable during a tested migration. Detailed schemas and file ownership are
in design.md. No new database, Redis, broker, vector index or agent framework is
proposed for this extension.
