#!/usr/bin/env bash
set -euo pipefail

container=momentum-ci-mongo-replica
port=27018
image=mongo:8.0.18@sha256:ea2d3389d685f1cbd41cbad8c9d0fb1a7448ede26263cde4e5e61aa9050d7783
docker run --detach --name "$container" --publish "127.0.0.1:$port:$port" \
  "$image" --replSet momentum-ci --port "$port" --bind_ip_all >/dev/null

for attempt in {1..30}; do
  if docker exec "$container" mongosh --quiet --port "$port" \
    --eval 'db.adminCommand({ping:1}).ok' >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

docker exec "$container" mongosh --quiet --port "$port" --eval \
  'rs.initiate({_id:"momentum-ci",members:[{_id:0,host:"127.0.0.1:27018"}]})'

for attempt in {1..30}; do
  if docker exec "$container" mongosh --quiet --port "$port" --eval \
    'quit(db.hello().isWritablePrimary ? 0 : 1)' >/dev/null 2>&1; then
    printf 'MOMENTUM_TEST_MONGO_REPLICA_PORT=%s\n' "$port" >> "$GITHUB_ENV"
    exit 0
  fi
  sleep 2
done
echo 'MongoDB replica set did not elect a primary.' >&2
exit 1
