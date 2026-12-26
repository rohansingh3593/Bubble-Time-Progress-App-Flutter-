# Momentum disaster recovery

Use [storage upgrade and rollback](storage-upgrade-and-rollback.md) for Hive, attachment integrity and Android recovery. Preserve the original database, attachments and migration receipts. Restore into a fresh isolated data directory and compare stable keys, data hashes and post-upgrade writes before considering a return to service. Preserve the Android production app ID and compatible signer. Reserve a new higher version code for a forward recovery candidate and verify that its reader supports the schema already written by the failed version.

## Isolated local restore

1. Stop the application before copying native storage. Keep the Hive file,
   attachments and migration snapshots from the same point in time.
2. Restore into a disposable data directory or browser profile. Compare
   stable task IDs, counts, attachments and settings with the original.
3. Reopen the restored copy and save a synthetic edit. Stop and restart the
   process. Verify the edit and the original content.
4. Record the snapshot time, elapsed restore time, application version and
   any changes made after the snapshot. Keep the original storage and APK
   until the recovery has been verified.

Use [mobile data recovery](mobile-data-recovery.md) when the source app
cannot open its database. The earlier server recovery runbook is available
on `feature/future-backend`.
