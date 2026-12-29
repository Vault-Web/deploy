#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "${SCRIPT_DIR}/../docker-compose.deploy.yml" ]; then
  ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
else
  ROOT_DIR="${DEPLOY_DIR:-/opt/deploy}"
fi
# shellcheck source=vaultwarden-common.sh
source "${ROOT_DIR}/scripts/vaultwarden-common.sh"

SRC="${VAULTWARDEN_DATA_DIR:-/data/vaultwarden}/"
MNT="${BACKUP_MNT:-/mnt/backup5tb}"
DST_BASE="${MNT}/vaultwarden-backups"
TS="$(date +%F_%H-%M-%S)"
DST="${DST_BASE}/${TS}"
LATEST="${DST_BASE}/latest"
KEEP="${VAULTWARDEN_BACKUP_KEEP:-5}"
if [[ ! "$KEEP" =~ ^[1-9][0-9]*$ ]]; then
  echo "VAULTWARDEN_BACKUP_KEEP must be a positive integer." >&2
  exit 2
fi
INITIAL_STATE="$(vaultwarden_state)"

mountpoint -q "${MNT}" || mount "${MNT}"
mkdir -p "${DST_BASE}"
if [[ -e "$DST" || -L "$DST" ]]; then
  echo "Vaultwarden snapshot path already exists. Retry with a new timestamp." >&2
  exit 1
fi

restart_if_needed() {
  compose start vaultwarden >/dev/null
}

if [[ "$INITIAL_STATE" == running ]]; then
  compose stop vaultwarden >/dev/null
  trap restart_if_needed EXIT
fi

# Mounting can take time. Recheck immediately before the copy.
require_vaultwarden_stopped

if [ -L "${LATEST}" ] && [ -d "$(readlink -f "${LATEST}")" ]; then
  PREV="$(readlink -f "${LATEST}")"
  rsync -aH --delete --numeric-ids --link-dest="${PREV}" "${SRC}" "${DST}/"
else
  rsync -aH --delete --numeric-ids "${SRC}" "${DST}/"
fi

ln -sfn "${DST}" "${LATEST}"

# Keep the published snapshot. Only prune older directories named by this script.
find "$DST_BASE" -mindepth 1 -maxdepth 1 -type d -regextype posix-extended \
  -regex '.*/[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}' -printf '%f\n' \
  | LC_ALL=C sort -r | awk -v now="$TS" -v keep="$KEEP" '$0 < now && ++older >= keep' \
  | while IFS= read -r old; do
    rm -rf -- "${DST_BASE}/${old}"
  done

echo "Vaultwarden backup written to ${DST}"
