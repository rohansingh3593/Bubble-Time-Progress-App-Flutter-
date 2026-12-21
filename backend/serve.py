"""Run the single-worker sync service behind a same-host TLS proxy."""

import logging
import os

import uvicorn


def main():
    if os.getenv("MOMENTUM_ENVIRONMENT") != "production":
        raise SystemExit("Set MOMENTUM_ENVIRONMENT=production for this deployment entry point.")
    logging.basicConfig(level=logging.INFO)
    uvicorn.run(
        "main:app",
        host="127.0.0.1", port=8000, workers=1, lifespan="on",
        proxy_headers=True, forwarded_allow_ips="127.0.0.1", access_log=False,
        # The Uvicorn websockets transport includes query strings in INFO logs.
        log_level="warning",
        ws="websockets", ws_max_size=4096, ws_max_queue=4,
        ws_ping_interval=20, ws_ping_timeout=20, ws_per_message_deflate=False,
        limit_concurrency=512, timeout_keep_alive=5, timeout_graceful_shutdown=30,
    )


if __name__ == "__main__":
    main()
