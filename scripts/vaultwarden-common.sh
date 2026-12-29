#!/usr/bin/env bash
# Shared by the Vaultwarden backup and restore scripts after resolving ROOT_DIR.
ENV_FILE="${ROOT_DIR}/.env"
COMPOSE_FILE="${ROOT_DIR}/docker-compose.deploy.yml"

if [[ ! -f "$COMPOSE_FILE" ]]; then
  echo "Compose file not found: $COMPOSE_FILE" >&2
  exit 1
fi

# Lock this deployment through the backup's restart trap. A concurrent restore
# must never copy files while a backup is bringing the service back up.
exec 9<"$ROOT_DIR"
if ! flock -n 9; then
  echo "Cannot lock the deployment for Vaultwarden backup or restore. Check for an active job." >&2
  exit 1
fi

if [[ -f "$ENV_FILE" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a
fi

compose() {
  docker compose -f "$COMPOSE_FILE" "$@"
}

vaultwarden_state() {
  local state
  # A failed query can return empty or partial output. Only a successful query
  # with no container or a known inactive state permits an offline copy.
  if ! state="$(compose ps --all --format '{{.State}}' vaultwarden)"; then
    echo "Cannot determine Vaultwarden state. Check Docker Compose before retrying." >&2
    return 1
  fi
  case "$state" in
    running) echo running ;;
    ''|created|exited) echo stopped ;;
    *)
      echo "Unexpected Vaultwarden state. Check docker compose -f $COMPOSE_FILE ps -a vaultwarden." >&2
      return 1 ;;
  esac
}

require_vaultwarden_stopped() {
  local state
  state="$(vaultwarden_state)" || return 1
  if [[ "$state" != stopped ]]; then
    echo "Vaultwarden is running. Stop it before copying data." >&2
    echo "  docker compose -f $COMPOSE_FILE stop vaultwarden" >&2
    return 1
  fi
}
