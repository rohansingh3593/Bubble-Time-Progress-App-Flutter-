import os
from collections.abc import Iterator
from contextlib import closing, contextmanager

from dotenv import load_dotenv
from motor.motor_asyncio import AsyncIOMotorClient, AsyncIOMotorCollection

load_dotenv()

MONGO_URL = os.getenv("MONGO_URL", "mongodb://localhost:27017")
MONGO_DATABASE = os.getenv("MONGO_DATABASE", "momentum_task_app")


@contextmanager
def open_tasks_collection() -> Iterator[AsyncIOMotorCollection]:
    with closing(AsyncIOMotorClient(MONGO_URL, timeoutMS=8000)) as client:
        yield client[MONGO_DATABASE]["tasks"]
