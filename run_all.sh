#!/usr/bin/env bash
# Builds the database in Docker, answers the business questions and runs the SQL tests.
# DELETES and rebuilds the hub database's schemas. Exits with an error if anything fails.
#   bash run_all.sh [container] [port]      defaults: labdb 5432
set -euo pipefail
cd "$(dirname "$0")"
export MSYS_NO_PATHCONV=1   # stops Git Bash on Windows rewriting container paths

container="${1:-labdb}"
port="${2:-5432}"

if ! docker container inspect "$container" >/dev/null 2>&1; then
    docker run --name "$container" -e POSTGRES_PASSWORD=lab -p "$port:5432" -d postgres:17 >/dev/null
else
    docker start "$container" >/dev/null
fi

# PostgreSQL accepts network connections only once its first-time setup has finished.
ready=false
for _ in $(seq 60); do
    if docker exec "$container" pg_isready -q -h 127.0.0.1 -U postgres; then ready=true; break; fi
    sleep 1
done
if [ "$ready" = false ]; then echo "PostgreSQL did not start in $container" >&2; exit 1; fi

exists=$(docker exec "$container" psql -U postgres -At -c "SELECT count(*) FROM pg_database WHERE datname = 'hub'")
if [ "$exists" = 0 ]; then docker exec "$container" createdb -U postgres hub; fi

docker exec "$container" mkdir -p /hub
docker cp data/. "$container:/data"
docker cp exploration "$container:/hub"
docker cp sql "$container:/hub"

docker exec -e PGOPTIONS="-c client_min_messages=warning" "$container" \
    psql -U postgres -d hub -q -f /hub/sql/run_all.sql

echo
echo "Tests"
failed=0
for test in sql/tests/test_*.sql; do
    if output=$(docker exec "$container" psql -U postgres -d hub -q -t -f "/hub/$test" 2>&1); then stopped=0; else stopped=1; fi
    passes=$(grep -cE '^ *PASS' <<<"$output" || true)
    if [ "$stopped" = 1 ] || [ "$passes" = 0 ] || grep -qE '^ *FAIL' <<<"$output"; then
        echo "FAILED  $test"
        grep -vE '^ *(PASS.*)?$' <<<"$output" || true
        failed=1
    else
        echo "passed  $test ($passes checks)"
    fi
done
if [ "$failed" = 1 ]; then echo "Some tests failed" >&2; exit 1; fi
echo "All tests passed"
