#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${ROOT_DIR}/.env"
COMPOSE_FILE="${ROOT_DIR}/docker-compose.yml"
CLEANUP_SCRIPT="${ROOT_DIR}/cleanup-old-containers.sh"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "[ERROR] .env not found: ${ENV_FILE}"
  exit 1
fi

if [[ ! -f "${COMPOSE_FILE}" ]]; then
  echo "[ERROR] docker-compose.yml not found: ${COMPOSE_FILE}"
  exit 1
fi

# shellcheck disable=SC1090
source "${ENV_FILE}"

log() { echo "[INFO] $*"; }
warn() { echo "[WARN] $*"; }
err() { echo "[ERROR] $*"; }

require_cmd() {
  local cmd="$1"
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    err "Command not found: ${cmd}"
    exit 1
  fi
}

check_docker_tools() {
  log "Checking Docker and Compose plugin..."
  require_cmd docker
  if ! docker info >/dev/null 2>&1; then
    err "Docker daemon is not running or not accessible."
    exit 1
  fi
  if ! docker compose version >/dev/null 2>&1; then
    err "Docker Compose plugin is missing. Install Docker Compose plugin and retry."
    exit 1
  fi
}

port_in_use_by_other() {
  local port="$1"
  local allowed_regex="$2"
  local out pids

  out="$(docker ps --format '{{.Names}} {{.Ports}}' | rg "0\.0\.0\.0:${port}->|:::${port}->" || true)"
  if [[ -n "${out}" ]]; then
    if ! echo "${out}" | rg -q "${allowed_regex}"; then
      echo "${out}"
      return 0
    fi
  fi

  pids="$(ss -ltnp | awk -v p=":${port}" '$4 ~ p {print $0}' || true)"
  if [[ -n "${pids}" ]]; then
    if ! echo "${pids}" | rg -q "docker-proxy|containerd"; then
      echo "${pids}"
      return 0
    fi
  fi

  return 1
}

check_ports() {
  log "Checking ports ${NEXTCLOUD_EXTERNAL_PORT} and ${ONLYOFFICE_EXTERNAL_PORT}..."

  if conflict="$(port_in_use_by_other "${NEXTCLOUD_EXTERNAL_PORT}" '^nextcloud ')"; then
    err "Port ${NEXTCLOUD_EXTERNAL_PORT} is busy by another process/container:"
    echo "${conflict}"
    exit 1
  fi

  if conflict="$(port_in_use_by_other "${ONLYOFFICE_EXTERNAL_PORT}" '^onlyoffice ')"; then
    err "Port ${ONLYOFFICE_EXTERNAL_PORT} is busy by another process/container:"
    echo "${conflict}"
    exit 1
  fi
}

confirm_cleanup_if_needed() {
  local conflicts=()
  local names=(
    "nextcloud-docker-app-1"
    "nextcloud-docker-db-1"
    "nextcloud-docker-redis-1"
    "nextcloud-docker-onlyoffice-1"
    "nextcloud"
    "nextcloud-db"
    "nextcloud-redis"
    "onlyoffice"
  )

  for c in "${names[@]}"; do
    if docker ps -a --format '{{.Names}}' | grep -qx "${c}"; then
      conflicts+=("${c}")
    fi
  done

  if (( ${#conflicts[@]} == 0 )); then
    log "No old conflicting containers found."
    return
  fi

  warn "Found potentially conflicting containers: ${conflicts[*]}"
  read -r -p "Do you want to remove old conflicting containers? [y/N]: " answer
  if [[ "${answer}" =~ ^[Yy]$ ]]; then
    "${CLEANUP_SCRIPT}"
  else
    err "Cleanup declined. Stop old containers manually and rerun setup."
    exit 1
  fi
}

ensure_volumes() {
  log "Ensuring required Docker volumes exist..."
  local vols=(
    nextcloud_html nextcloud_db nextcloud_redis
    onlyoffice_logs onlyoffice_data onlyoffice_lib onlyoffice_db onlyoffice_cache onlyoffice_redis
  )
  for v in "${vols[@]}"; do
    if ! docker volume inspect "${v}" >/dev/null 2>&1; then
      docker volume create "${v}" >/dev/null
      log "Created volume: ${v}"
    fi
  done
}

compose_up() {
  log "Starting containers via docker compose..."
  docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d
}

wait_for_health() {
  local container="$1"
  local timeout="$2"
  local waited=0

  log "Waiting for healthy container: ${container}"
  while (( waited < timeout )); do
    local status
    status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "${container}" 2>/dev/null || true)"
    if [[ "${status}" == "healthy" || "${status}" == "running" ]]; then
      log "Container ${container} is ${status}."
      return 0
    fi
    sleep 5
    waited=$((waited + 5))
  done

  err "Container ${container} did not become healthy in ${timeout}s"
  docker logs --tail 80 "${container}" || true
  return 1
}

wait_for_stack() {
  wait_for_health "${DB_CONTAINER}" 180
  wait_for_health "${REDIS_CONTAINER}" 120
  wait_for_health "${NEXTCLOUD_CONTAINER}" 300
  wait_for_health "${ONLYOFFICE_CONTAINER}" 300
}

occ() {
  docker exec -u www-data "${NEXTCLOUD_CONTAINER}" php occ "$@"
}

configure_nextcloud() {
  log "Configuring Nextcloud + OnlyOffice integration..."

  local retries=36
  local ok=0
  for ((i=1; i<=retries; i++)); do
    if occ status >/dev/null 2>&1; then
      ok=1
      break
    fi
    sleep 5
  done

  if (( ok == 0 )); then
    err "Nextcloud OCC is not ready."
    docker logs --tail 100 "${NEXTCLOUD_CONTAINER}" || true
    exit 1
  fi

  occ app:install onlyoffice || true
  occ app:enable onlyoffice

  occ config:app:set onlyoffice DocumentServerUrl --value="${DOCUMENT_SERVER_URL}"
  occ config:app:set onlyoffice DocumentServerInternalUrl --value="${DOCUMENT_SERVER_INTERNAL_URL}"
  occ config:app:set onlyoffice StorageUrl --value="${STORAGE_URL}"
  occ config:app:set onlyoffice jwt_secret --value="${JWT_SECRET}"
  occ config:app:set onlyoffice jwt_header --value="${JWT_HEADER}"

  occ config:system:set trusted_domains 1 --value="${SERVER_IP}"
  occ config:system:set trusted_domains 2 --value="${SERVER_IP}:${NEXTCLOUD_EXTERNAL_PORT}"
  occ config:system:set overwrite.cli.url --value="http://${SERVER_IP}:${NEXTCLOUD_EXTERNAL_PORT}"
  occ config:system:set overwritehost --value="${SERVER_IP}:${NEXTCLOUD_EXTERNAL_PORT}"
  occ config:system:set overwriteprotocol --value="http"
  occ config:system:set allow_local_remote_servers --type=bool --value=true
  occ maintenance:repair --include-expensive || true
}

verify_jwt_alignment() {
  log "Verifying OnlyOffice JWT configuration..."
  if ! docker exec "${ONLYOFFICE_CONTAINER}" bash -lc "grep -q '\"secret\"[[:space:]]*:[[:space:]]*\"${JWT_SECRET}\"' /etc/onlyoffice/documentserver/local.json"; then
    err "JWT secret mismatch in OnlyOffice local.json"
    docker exec "${ONLYOFFICE_CONTAINER}" bash -lc "sed -n '1,220p' /etc/onlyoffice/documentserver/local.json" || true
    exit 1
  fi

  local occ_secret
  occ_secret="$(occ config:app:get onlyoffice jwt_secret || true)"
  if [[ "${occ_secret}" != "${JWT_SECRET}" ]]; then
    err "JWT secret mismatch in Nextcloud onlyoffice app config"
    exit 1
  fi

  log "JWT configuration is aligned."
}

health_checks() {
  log "Running HTTP and internal connectivity checks..."

  curl -fsS "http://${SERVER_IP}:${NEXTCLOUD_EXTERNAL_PORT}/status.php" >/dev/null
  curl -fsS "http://${SERVER_IP}:${ONLYOFFICE_EXTERNAL_PORT}/welcome/" >/dev/null

  docker exec "${NEXTCLOUD_CONTAINER}" php -r '$f=@fsockopen("onlyoffice",80,$e,$s,5); if(!$f){fwrite(STDERR,"no onlyoffice\n"); exit(1);} fclose($f);'
  docker exec "${NEXTCLOUD_CONTAINER}" php -r '$f=@fsockopen("nextcloud-db",3306,$e,$s,5); if(!$f){fwrite(STDERR,"no db\n"); exit(1);} fclose($f);'
  docker exec "${NEXTCLOUD_CONTAINER}" php -r '$f=@fsockopen("nextcloud-redis",6379,$e,$s,5); if(!$f){fwrite(STDERR,"no redis\n"); exit(1);} fclose($f);'

  log "All health checks passed."
}

final_status() {
  cat <<MSG

================= DEPLOYMENT COMPLETE =================
Containers:
  - ${NEXTCLOUD_CONTAINER}
  - ${DB_CONTAINER}
  - ${REDIS_CONTAINER}
  - ${ONLYOFFICE_CONTAINER}

Open in browser:
  - Nextcloud:  http://${SERVER_IP}:${NEXTCLOUD_EXTERNAL_PORT}
  - OnlyOffice: http://${SERVER_IP}:${ONLYOFFICE_EXTERNAL_PORT}

Nextcloud admin credentials:
  - user: ${NEXTCLOUD_ADMIN_USER}
  - pass: ${NEXTCLOUD_ADMIN_PASSWORD}

Diagnostics:
  - docker compose ps
  - docker logs ${NEXTCLOUD_CONTAINER}
  - docker logs ${ONLYOFFICE_CONTAINER}
  - docker logs ${DB_CONTAINER}
  - docker logs ${REDIS_CONTAINER}
=======================================================
MSG
}

main() {
  check_docker_tools
  check_ports
  confirm_cleanup_if_needed
  ensure_volumes
  compose_up
  wait_for_stack
  configure_nextcloud
  verify_jwt_alignment
  health_checks
  final_status
}

main "$@"
