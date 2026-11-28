#!/usr/bin/env bash
set -euo pipefail
cd /runner

# The named volume contains registration, credentials, updates and the workspace.
# Neither stopping nor recreating the container removes its GitHub registration.
if [[ ! -f ./config.sh ]]; then
  cp -a /opt/runner-dist/. /runner/
fi

case "${1:-run}" in
  register)
    if [[ -f .runner ]]; then
      echo 'This volume is already registered; start the runner without registering again.'
      exit 0
    fi
    : "${RUNNER_REGISTRATION_TOKEN:?Provide a short-lived repository registration token}"
    ./config.sh --unattended \
      --url "$RUNNER_REPOSITORY_URL" \
      --token "$RUNNER_REGISTRATION_TOKEN" \
      --name "$RUNNER_NAME" \
      --labels "$RUNNER_LABELS" \
      --work _work
    ;;
  run)
    if [[ ! -f .runner ]]; then
      echo 'Register once: docker compose -f compose.runner.yml run --rm -e RUNNER_REGISTRATION_TOKEN runner register' >&2
      exit 1
    fi
    docker info --format '{{.ServerVersion}}'
    exec ./run.sh
    ;;
  *)
    exec "$@"
    ;;
esac
