# Momentum technical architecture

Momentum's Android, Windows and standalone web apps read and write their own
local data. Android Local Web gives one paired laptop browser access to the
phone's existing store on the same Wi-Fi network or hotspot.

```mermaid
flowchart LR
  ui["Phone Flutter screens"] --> service["HiveService"]
  browser["Paired laptop dashboard"] <-->|"Private LAN"| server["Phone Local Web server"]
  server --> service
  service --> store["On-device Hive and attachments"]
  store -->|"Hive listeners"| ui
```

## Local data and updates

`lib/main.dart` opens storage before it renders application data.
`HiveService` owns the native Hive box, its write queues and change listeners.
The standalone web app uses the browser's IndexedDB. Each Chrome profile has
its own store. The phone's Local Web page reads and writes the phone's store
and refreshes while the paired tab is active.

Civil-date keys in `Box<List>('tasksBox')` hold task records. Reserved keys
hold settings, other local records and recovery intents. The schema marker
is version 5. Task and TaskStep adapter IDs and persisted fields remain
compatible with previous versions. Migration code backs up the source before
updating old records. Interrupted task date moves use an on-device recovery
intent. Productivity snapshots and Journey entries derive from the local data.
Old account and pending-operation records are kept for compatibility.

Use the [storage upgrade and rollback guide](operations/storage-upgrade-and-rollback.md)
and [mobile data recovery](operations/mobile-data-recovery.md) to recover a copy of a
database with its matching attachments.

## Local Web

`LocalWebController` manages Android's local network permission, Wi-Fi or
hotspot address selection, sharing lifetime and pairing. `LocalWebServer`
serves the dashboard and its scoped routes on that address. Browser writes
use the same storage rules as phone edits. Stale edits can be rejected and
reviewed against the updated record. Pairing is session-scoped and shares a
limited set of fields. See [Local Web](guides/local-web.md) for connection, privacy
and testing details.

## Offline assets

The app loads bundled typefaces and wallpaper. The standalone Chrome build
loads its rendering resources from the build directory. Offline speech uses
a bundled model on supported native targets, with local task interpretation
for English, Hindi and mixed speech. Magic Todo can use imported compatible
on-device models. See [offline voice](OFFLINE_VOICE.md).

The earlier hosted architecture, client, server and deployment references are
preserved on `feature/future-backend`.
