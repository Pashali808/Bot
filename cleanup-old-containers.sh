#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${ROOT_DIR}/.env"

if [[ -f "${ENV_FILE}" ]]; then
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
fi

OLD_CONTAINERS=(
  "nextcloud-docker-app-1"
  "nextcloud-docker-db-1"
  "nextcloud-docker-redis-1"
  "nextcloud-docker-onlyoffice-1"
  "nextcloud"
  "nextcloud-db"
  "nextcloud-redis"
  "onlyoffice"
)

PROJECT_LABELS=(
  "com.docker.compose.project=nextcloud-docker"
)

echo "[INFO] Searching for conflicting containers..."
for name in "${OLD_CONTAINERS[@]}"; do
  if docker ps -a --format '{{.Names}}' | grep -qx "${name}"; then
    echo "[INFO] Removing container: ${name}"
    docker rm -f "${name}" >/dev/null
  fi
done

for label in "${PROJECT_LABELS[@]}"; do
  ids="$(docker ps -aq --filter "label=${label}")"
  if [[ -n "${ids}" ]]; then
    echo "[INFO] Removing containers by label ${label}"
    # shellcheck disable=SC2086
    docker rm -f ${ids} >/dev/null
  fi
done

echo "[INFO] Cleanup complete."
