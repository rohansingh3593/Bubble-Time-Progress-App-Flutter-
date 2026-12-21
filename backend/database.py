import os
from collections.abc import Iterator
from contextlib import closing, contextmanager

from dotenv import load_dotenv
from motor.motor_asyncio import AsyncIOMotorClient, AsyncIOMotorCollection
from pymongo.errors import ConfigurationError, InvalidName

if os.getenv("MOMENTUM_ENVIRONMENT") != "production":
    load_dotenv()

MONGO_URL = os.getenv("MONGO_URL", "mongodb://localhost:27017")
MONGO_DATABASE = os.getenv("MONGO_DATABASE", "momentum_task_app")


@contextmanager
def open_tasks_collection() -> Iterator[AsyncIOMotorCollection]:
    try:
        # Snapshot revisions track the single API writer. Primary reads
        # prevent replica lag from changing a snapshot between pages.
        client = AsyncIOMotorClient(MONGO_URL, timeoutMS=8000, readPreference="primary")
    except (ConfigurationError, ValueError):
        raise RuntimeError("Invalid MongoDB connection configuration.") from None
    with closing(client):
        try:
            collection = client[MONGO_DATABASE]["tasks"]
        except (InvalidName, ValueError):
            raise RuntimeError("Invalid MongoDB database name.") from None
        yield collection
