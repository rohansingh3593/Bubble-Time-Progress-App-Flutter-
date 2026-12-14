"""Check the configured MongoDB connection before launching the backend."""

import os
import sys


def check_connection():
    try:
        from dotenv import load_dotenv
        from pymongo import MongoClient
        from pymongo.errors import ConfigurationError, OperationFailure, PyMongoError
    except ImportError:
        return "MongoDB client dependencies are missing. Rerun without -SkipInstall."

    load_dotenv()
    default_url = "mongodb://localhost:27017"
    url = os.getenv("MONGO_URL", default_url)
    try:
        with MongoClient(
            url, serverSelectionTimeoutMS=5000, connectTimeoutMS=5000, timeoutMS=5000
        ) as client:
            client.admin.command("ping")
    except (ConfigurationError, ValueError):
        return "MongoDB configuration is invalid. Check -MongoUrl or MONGO_URL."
    except OperationFailure:
        return "MongoDB rejected the connection. Check the credentials and authentication database."
    except PyMongoError:
        endpoint = " on localhost:27017" if url == default_url else ""
        return (
            f"MongoDB did not respond{endpoint}. "
            "Start MongoDB or supply a reachable development URI with -MongoUrl or MONGO_URL."
        )
    return None


if __name__ == "__main__":
    error = check_connection()
    if error:
        print(error)
        sys.exit(1)
