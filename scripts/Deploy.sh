#!/usr/bin/env bash
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
compose=(docker compose --project-name cleanarquitecture-deploy --project-directory "$root" -f "$root/compose.deploy.yml")
if [[ $# -gt 0 ]]; then
  compose+=(--env-file "$1")
fi

cd "$root/deploy/artifact"
sha256sum --check demo.jar.sha256
docker info --format '{{.ServerVersion}}'
"${compose[@]}" config --quiet
port="$("${compose[@]}" config --format json | python3 -c 'import json,sys; print(json.load(sys.stdin)["services"]["nginx"]["ports"][0]["published"])')"
"${compose[@]}" up --detach --build --wait --wait-timeout 240

# The runner is a sibling container, so localhost is not the Windows host.
# Run the HTTP check through Nginx inside its container, preserving the public Host.
base_url="http://localhost:$port"
response=""
for attempt in {1..12}; do
  if response="$("${compose[@]}" exec -T nginx wget -qO- --header="Host: localhost:$port" http://127.0.0.1/api/persons/all)"; then
    break
  fi
  if [[ $attempt -eq 12 ]]; then
    echo 'GET through Nginx failed after deployment' >&2
    exit 1
  fi
  sleep 2
done
printf '%s' "$response" | python3 -c 'import json,sys; data=json.load(sys.stdin); assert isinstance(data,list), "Expected a list of persons"'
"${compose[@]}" exec -T nginx wget -qO- --header="Host: localhost:$port" http://127.0.0.1/v3/api-docs \
  | python3 -c 'import json,sys; doc=json.load(sys.stdin); assert doc["servers"][0]["url"].rstrip("/")==sys.argv[1], "Incorrect Swagger origin"' "$base_url"
expected_hash="$(awk '{print $1}' demo.jar.sha256)"
container_hash="$("${compose[@]}" exec -T backend sha256sum /app/demo.jar | awk '{print $1}')"
if [[ "$expected_hash" != "$container_hash" ]]; then
  echo 'The deployed JAR differs from the tested artifact' >&2
  exit 1
fi
echo "GET $base_url/api/persons/all -> HTTP 200; deployed SHA-256: $container_hash"
"${compose[@]}" ps
