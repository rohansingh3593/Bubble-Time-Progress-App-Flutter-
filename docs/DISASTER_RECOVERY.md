# Momentum disaster recovery

Use [storage upgrade and rollback](STORAGE_UPGRADE_AND_ROLLBACK.md) for Hive, attachment integrity and Android recovery. Preserve the original database, attachments and migration receipts. Restore into a fresh isolated data directory and compare stable keys, data hashes and post-upgrade writes before considering a return to service. Preserve the Android production app ID and compatible signer. Reserve a new higher version code for a forward recovery candidate and verify that its reader supports the schema already written by the failed version.

## Backend backup and restore

Proposed recovery objectives are a one-hour RPO with managed point-in-time backups, a four-hour RTO, daily retained snapshots for 30 days, and a restore exercise before storage-changing releases and at least quarterly. The infrastructure owner must confirm the schedule, costs and retention. Prefer the database provider's encrypted scheduled backups and test restoring with an independent authorized identity. Retain database settings, compatible application images and environment configuration references separately. Keep encryption keys and credentials in the approved recovery secret store.

For self-managed deployments, use a supported [MongoDB backup method](https://www.mongodb.com/docs/manual/core/backups/) consistent with the topology. For a replica set that accepts writes during a logical dump, use the MongoDB Tools oplog procedure against a dedicated replica-set backup target and validate the full restore to an isolated compatible deployment. For a database-scoped logical dump, quiesce application writes for the backup window or use a provider snapshot. Specify approved credential configuration with a protected MongoDB Tools `--config` file under access controls and dispose of that temporary credential file after use. Encrypt data at rest and in transit and capture an archive checksum. [MongoDB dump guidance](https://www.mongodb.com/docs/database-tools/mongodump/) · [MongoDB restore guidance](https://www.mongodb.com/docs/database-tools/mongorestore/)

Restore a selected backup to a fresh, isolated target. Confirm deployment name, exact recovery point, replica-set requirements and database major version or feature compatibility version. Compare record counts and canonical hashes, the unique owner/task index, owner migration binding and sample account snapshots. Validate a supported client reconnect and a new synthetic revision. Record elapsed recovery time and any known writes after the backup point. Treat those writes as reconciliation work. Obtain explicit authorization before production traffic is routed to a recovered database.

## Isolated filesystem recovery drill

The drill starts a private MongoDB standalone on loopback and populates synthetic records for two owners with overlapping task IDs, revision metadata, legacy fields and a migration binding. It locks writes while taking a local filesystem copy and restores that copy to a separate temporary MongoDB data directory. It compares counts, canonical BSON hashes, index definitions, migration state and authenticated task snapshots, then verifies rejection of a duplicate owner/task identity. A source write after the backup also verifies that recovery returns to the expected point in time. The retained JSON contains hashes and timings. MongoDB binaries and database files are outside evidence and the temporary databases are disposed after the exercise.

```powershell
New-Item -ItemType Directory -Path ci-results/phase11 -Force | Out-Null
python tool/ci/mongo_recovery_drill.py --mongod 'C:/Program Files/MongoDB/Server/9.0/bin/mongod.exe' --output ci-results/phase11/mongo-recovery.json
```

```bash
mkdir -p ci-results/phase11
python tool/ci/mongo_recovery_drill.py --mongod "$(command -v mongod)" --output ci-results/phase11/mongo-recovery.json
```

Run it after installing the locked runtime and test dependencies. The filesystem exercise requires space for three temporary data copies. The local Windows exercise completed on MongoDB 9.0.9 with six matching tasks, matching index and migration hashes, two matching account snapshots and a 3.59-second restore. Confirm production backup retention, encryption, replica-set recovery and alert delivery using the actual provider in staging. [Local exercise receipt](testing/phase11/mongo-recovery.json) · [MongoDB filesystem backup guidance](https://www.mongodb.com/docs/manual/tutorial/backup-with-filesystem-snapshots/)

## Failed deployment

The deployment owner stops traffic to a failing backend and preserves its logs, current database, deployment inputs and exact commit. Return to the last compatible backend only after proving its read and write compatibility with any new schema. If compatibility is uncertain, keep writes paused and qualify a forward fix against a restored staging copy. Restoring a previous backup requires a documented reconciliation plan for post-backup writes. Confirm both probes and account isolation before reopening traffic.
