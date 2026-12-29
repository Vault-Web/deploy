#!/usr/bin/env bash
# Shared by the host backup jobs. Never source the application's .env as shell code.
set -euo pipefail
umask 077

MNT="$(realpath -e "${BACKUP_MNT:-/mnt/backup5tb}")"
KEEP="${BACKUP_KEEP:-5}"
if [[ ! "${KEEP}" =~ ^[1-9][0-9]*$ ]] || ! [ "${KEEP}" -gt 0 ] 2>/dev/null; then
  echo 'BACKUP_KEEP must be a positive integer in the supported range' >&2
  exit 2
fi
exec 9>"${BACKUP_LOCK:-/run/lock/vaultweb-backups.lock}"
LOCK_WAIT="${BACKUP_LOCK_WAIT_SECONDS:-3600}"
[[ "${LOCK_WAIT}" =~ ^[1-9][0-9]*$ ]] || { echo 'BACKUP_LOCK_WAIT_SECONDS must be positive' >&2; exit 2; }
flock -w "${LOCK_WAIT}" 9 || { echo 'Timed out waiting for another backup or verification job' >&2; exit 1; }
MOUNTED=false
WORK=''
RESTORE=''
cleanup() {
  local status=$?
  trap - EXIT
  if [ -n "${WORK}" ]; then rm -rf -- "${WORK}" || status=1; fi
  if [ -n "${RESTORE}" ]; then rm -rf -- "${RESTORE}" || status=1; fi
  if [ "${MOUNTED}" = true ]; then
    sync || status=1
    umount "${MNT}" || status=1
  fi
  if [ "${status}" -ne 0 ]; then echo 'Backup/restore verification FAILED; see preceding error' >&2; fi
  exit "${status}"
}
trap cleanup EXIT
if ! mountpoint -q "${MNT}"; then
  mount "${MNT}"
  MOUNTED=true
fi
# Refuse to write onto the host filesystem if the backup disk is absent.
mountpoint -q "${MNT}"

protect_destination() {
  local base=$1 probe expected_uid
  [ ! -L "${base}" ] || { echo 'Backup directory must not be a symlink' >&2; exit 1; }
  mkdir -p "${base}"
  chmod 0700 "${base}"
  expected_uid="$(id -u)"
  [[ "$(stat -c '%a:%u' "${base}")" == "700:${expected_uid}" ]] || {
    echo 'Backup destination cannot enforce private owner-only permissions' >&2; exit 1;
  }
  # Probe filesystem semantics before writing a manifest or sensitive dump bytes.
  WORK="$(mktemp -d "${base}/.partial.XXXXXXXX")"
  probe="${WORK}/permissions"
  touch "${probe}"
  chmod 0640 "${probe}"
  [[ "$(stat -c %a "${probe}")" == 640 ]] || {
    echo 'Backup filesystem does not preserve POSIX permissions' >&2; exit 1;
  }
  chmod 0600 "${probe}"
  [[ "$(stat -c %a "${probe}")" == 600 ]] || {
    echo 'Backup filesystem cannot protect sensitive files' >&2; exit 1;
  }
  if [ "${expected_uid}" -eq 0 ]; then
    chown 65534:65534 "${probe}"
    [[ "$(stat -c '%u:%g' "${probe}")" == 65534:65534 ]] || {
      echo 'Backup filesystem does not preserve POSIX ownership' >&2; exit 1;
    }
  fi
  rm -rf -- "${WORK}"
  WORK=''
}

# Check the layout before pruning, reusing or opening a snapshot. Data
# integrity is checked separately against the manifest during verification.
has_snapshot_layout() {
  local snapshot=$1
  [[ -d "$snapshot" && ! -L "$snapshot" &&
     -d "$snapshot/data" && ! -L "$snapshot/data" &&
     -f "$snapshot/manifest.json" && ! -L "$snapshot/manifest.json" &&
     -f "$snapshot/COMPLETE" && ! -L "$snapshot/COMPLETE" ]]
}

publish_snapshot() {
  local base=$1 final=$2 name link previous old snapshot index=1
  local LC_ALL=C
  name="${final##*/}"
  link="${base}/.latest-$$"
  if [[ -e "$final" || -L "$final" || -e "$link" || -L "$link" ||
        ( -e "$base/latest" && ! -L "$base/latest" ) ]]; then
    echo "Snapshot or publication path already exists. Check $base before retrying." >&2
    return 1
  fi

  # Capture the previous generations under the lock, before the new one can
  # be counted or pruned. Only generated names can enter this line-based list.
  previous="$(find "$base" -mindepth 1 -maxdepth 1 -type d -regextype posix-extended \
    -regex '.*/backup-[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}-[1-9][0-9]*' \
    -printf '%f\n' | LC_ALL=C sort -rV)" || return 1

  mv -nT -- "$WORK" "$final"
  [[ ! -d "$WORK" ]] || return 1
  WORK=''
  ln -sT -- "$name" "$link"
  mv -Tf -- "$link" "$base/latest"

  # Reserve one slot for latest. Leave future-dated generations for manual
  # review after clock changes. The PID is not part of the timestamp.
  while IFS= read -r old; do
    [[ -z "$old" || "${old%-*}" > "${name%-*}" ]] && continue
    snapshot="${base:?}/${old}"
    has_snapshot_layout "$snapshot" || continue
    index=$((index + 1))
    if [ "$index" -gt "$KEEP" ]; then
      rm -rf -- "$snapshot"
    fi
  done <<< "$previous"
}
