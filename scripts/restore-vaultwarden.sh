#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: $0 /mnt/backup5tb/vaultwarden-backups/<snapshot|latest>" >&2
  exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "${SCRIPT_DIR}/../docker-compose.deploy.yml" ]; then
  ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
else
  ROOT_DIR="${DEPLOY_DIR:-/opt/deploy}"
fi
# shellcheck source=vaultwarden-common.sh
source "${ROOT_DIR}/scripts/vaultwarden-common.sh"

SNAP="$(readlink -f "$1")"
DST="${VAULTWARDEN_DATA_DIR:-/data/vaultwarden}/"

if [ ! -d "${SNAP}" ]; then
  echo "Snapshot not found: ${SNAP}" >&2
  exit 1
fi

require_vaultwarden_stopped

mkdir -p "${DST}"
rsync -aH --delete --numeric-ids "${SNAP}/" "${DST}"
echo "Vaultwarden data restored from ${SNAP} to ${DST}"
