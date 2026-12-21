"""Isolated sync credentials and a fresh in-memory collection for request tests."""

import hashlib
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

from bson import ObjectId
from pymongo import ReturnDocument
from pymongo.errors import DuplicateKeyError

ALICE_TOKEN = "alice-test-token-" * 3
BOB_TOKEN = "bob-test-token-" * 3
TEST_DIGESTS = {
    owner: hashlib.sha256(token.encode()).hexdigest()
    for owner, token in {"alice": ALICE_TOKEN, "bob": BOB_TOKEN}.items()
}


class TaskCollection:
    def __init__(self):
        self.rows = [
            {"_id": "1", "task_id": "legacy", "title": "Legacy task"},
            {"_id": "2", "task_id": "existing", "user_id": "bob"},
        ]
        self.create_index = AsyncMock()

    async def find(self, query):
        for row in self.rows:
            if row.get("user_id") == query["user_id"]:
                yield row

    @staticmethod
    def matches(row, query):
        return all(
            any(TaskCollection.matches(row, option) for option in value)
            if key == "$or"
            else row.get(key) == value
            for key, value in query.items()
        )

    async def find_one(self, query, projection=None):
        for row in self.rows:
            if self.matches(row, query):
                return dict(row)
        return None

    async def update_one(self, query, update, upsert=False):
        changes = update["$set"]
        for row in self.rows:
            if self.matches(row, query):
                row.update(changes)
                return SimpleNamespace(matched_count=1, upserted_id=None)
        if not upsert:
            return SimpleNamespace(matched_count=0, upserted_id=None)
        if await self.find_one({key: changes[key] for key in ("task_id", "user_id")}):
            raise DuplicateKeyError("simulated unique task key")
        # MongoDB seeds an upsert document from the filter's equality clauses.
        record_id = query["_id"] if "_id" in query else ObjectId()
        row = {"_id": record_id, **changes}
        self.rows.append(row)
        return SimpleNamespace(matched_count=0, upserted_id=row["_id"])

    async def find_one_and_update(self, query, update, *, return_document):
        assert return_document == ReturnDocument.AFTER
        for row in self.rows:
            if self.matches(row, query):
                row.update(update["$set"])
                return dict(row)
        return None

    async def delete_one(self, query):
        removed = await self.find_one_and_delete(query)
        return SimpleNamespace(deleted_count=int(removed is not None))

    async def find_one_and_delete(self, query):
        for index, row in enumerate(self.rows):
            if self.matches(row, query):
                return self.rows.pop(index)
        return None


def use_tasks(app, collection):
    return patch.object(app.state, "tasks_collection", collection, create=True)
