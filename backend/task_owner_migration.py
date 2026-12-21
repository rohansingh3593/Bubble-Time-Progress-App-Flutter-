"""Transactional conversion of legacy ownerless tasks during startup."""

from typing import Any

from motor.motor_asyncio import AsyncIOMotorClientSession, AsyncIOMotorCollection
from pymongo import ReadPreference
from pymongo.errors import DuplicateKeyError
from pymongo.read_concern import ReadConcern
from pymongo.write_concern import WriteConcern
from request_errors import log_failure

LEGACY_TASK_QUERY = {
    "user_id": None,
    # A MongoDB equality query for null also matches arrays containing null.
    "$expr": {"$in": [{"$type": "$user_id"}, ["missing", "null"]]},
}
LEGACY_OWNER_MIGRATION = "legacy-task-owner"


def verify_legacy_migration_owner(binding: dict[str, Any] | None, owner: str) -> None:
    if binding is not None and binding.get("owner") != owner:
        raise RuntimeError(
            "Legacy task migration is already bound to another owner. "
            "Review MOMENTUM_LEGACY_TASK_OWNER before retrying."
        )


def legacy_task_owner_conflict() -> RuntimeError:
    return RuntimeError(
        "Legacy task ownership conflicts with an existing task ID for the configured owner. "
        "Reconcile the records before retrying."
    )


async def migrate_legacy_task_owner(tasks_collection: AsyncIOMotorCollection, owner: str) -> int:
    database = tasks_collection.database
    majority_tasks = tasks_collection.with_options(
        read_concern=ReadConcern("majority"), read_preference=ReadPreference.PRIMARY,
    )
    migrations = database["task_owner_migrations"].with_options(
        read_concern=ReadConcern("majority"), read_preference=ReadPreference.PRIMARY,
    )
    pending = await majority_tasks.find_one(LEGACY_TASK_QUERY, {"_id": 1})
    verify_legacy_migration_owner(await migrations.find_one(LEGACY_OWNER_MIGRATION), owner)
    if pending is None:
        return 0

    topology = await database.client.admin.command("hello")
    if not topology.get("setName") and topology.get("msg") != "isdbgrid":
        raise RuntimeError(
            "Legacy task migration requires a MongoDB replica set or sharded cluster for transactions. "
            "Move the database to a transaction-capable deployment before retrying."
        )

    async def migrate(session: AsyncIOMotorClientSession) -> int:
        binding = await migrations.find_one(LEGACY_OWNER_MIGRATION, session=session)
        verify_legacy_migration_owner(binding, owner)

        # The owner/task unique index already rules out duplicate legacy task IDs.
        # Preflight the destination keys in the same snapshot as the ownership write.
        task_ids = []
        async for task in tasks_collection.find(LEGACY_TASK_QUERY, {"task_id": 1}, session=session):
            task_id = task.get("task_id")
            if not isinstance(task_id, str) or not task_id:
                raise RuntimeError("A legacy task has an invalid task ID. Reconcile the records before retrying.")
            task_ids.append(task_id)
        for start in range(0, len(task_ids), 256):
            if await tasks_collection.find_one(
                {"user_id": owner, "task_id": {"$in": task_ids[start:start + 256]}},
                {"_id": 1},
                session=session,
            ):
                raise legacy_task_owner_conflict()
        if not task_ids:
            return 0

        if binding is None:
            await migrations.insert_one({"_id": LEGACY_OWNER_MIGRATION, "owner": owner}, session=session)
        result = await tasks_collection.update_many(
            LEGACY_TASK_QUERY, {"$set": {"user_id": owner}}, session=session,
        )
        if result.modified_count != len(task_ids):
            raise RuntimeError("The legacy task set changed during migration. Retry startup.")
        return result.modified_count

    async with await database.client.start_session() as session:
        try:
            return await session.with_transaction(
                migrate,
                read_concern=ReadConcern("snapshot"),
                write_concern=WriteConcern("majority"),
                read_preference=ReadPreference.PRIMARY,
            )
        except DuplicateKeyError as error:
            verify_legacy_migration_owner(await migrations.find_one(LEGACY_OWNER_MIGRATION), owner)
            log_failure(error, operation="startup.database.migrate", category="database_conflict")
            raise legacy_task_owner_conflict() from None
