#!/usr/bin/env bash
# Only operate on a disposable deployment with fake Compose and a local test disk.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf -- "${TMP}"' EXIT
mkdir -p "$TMP"/{scripts,bin,disk,data,snapshot}
cp "$ROOT"/scripts/*vaultwarden*.sh "$TMP/scripts/"
touch "$TMP/docker-compose.deploy.yml"
export TRACE="$TMP/trace" PATH="$TMP/bin:$PATH" STOPPED="$TMP/stopped"
export BACKUP_MNT="$TMP/disk" VAULTWARDEN_DATA_DIR="$TMP/data"
printf 'current\n' >"$TMP/data/item"
printf 'previous\n' >"$TMP/snapshot/item"

cat >"$TMP/bin/docker" <<'SH'
#!/bin/sh
set -eu
shift 3 # compose -f <file>
echo "$*" >>"$TRACE"
case "$1" in
  ps)
    if [ -f "$STOPPED" ]; then
      echo exited
      exit "${AFTER_STOP_EXIT:-0}"
    fi
    printf '%s\n' "$STATE"
    exit "$PS_EXIT" ;;
  stop) touch "$STOPPED" ;;
  start) rm "$STOPPED" ;;
  *) exit 2 ;;
esac
SH
printf '#!/bin/sh\necho mountpoint >>"$TRACE"\nexit 0\n' >"$TMP/bin/mountpoint"
chmod +x "$TMP"/bin/*

backup() { bash "$TMP/scripts/backup-vaultwarden.sh"; }
restore() { bash "$TMP/scripts/restore-vaultwarden.sh" "$TMP/snapshot"; }
reject() {
  if "$@" >"$TMP/output" 2>&1; then
    echo "Expected $1 to refuse the operation" >&2
    exit 1
  fi
}

# Even valid-looking partial output cannot be used after a failed query.
for result in '1:' '1:exited' '1:running' '0:paused' '0:restarting' '0:unknown' $'0:running\nexited'; do
  export PS_EXIT="${result%%:*}" STATE="${result#*:}"
  : >"$TRACE"
  reject backup
  reject restore
  [[ "$(grep -c '^ps ' "$TRACE")" == 2 && "$(wc -l <"$TRACE")" == 2 ]]
  [[ ! -e "$BACKUP_MNT/vaultwarden-backups" && "$(cat "$TMP/data/item")" == current ]]
done

export PS_EXIT=0 STATE=running
: >"$TRACE"
VAULTWARDEN_BACKUP_KEEP=0 reject backup
VAULTWARDEN_BACKUP_KEEP=invalid reject backup
(
  exec 8<"$TMP"
  flock -n 8
  reject backup
  reject restore
)
[[ ! -s "$TRACE" && ! -e "$BACKUP_MNT/vaultwarden-backups" ]]

reject restore
[[ "$(wc -l <"$TRACE")" == 1 && "$(cat "$TMP/data/item")" == current ]]
AFTER_STOP_EXIT=1 reject backup
[[ ! -e "$STOPPED" && ! -e "$BACKUP_MNT/vaultwarden-backups/latest" ]]
: >"$TRACE"
backup
cmp "$TMP/data/item" "$BACKUP_MNT/vaultwarden-backups/latest/item"
[[ "$(grep -E '^(stop|start) ' "$TRACE")" == $'stop vaultwarden\nstart vaultwarden' ]]

printf '#!/bin/sh\nexit 23\n' >"$TMP/bin/rsync"
chmod +x "$TMP/bin/rsync"
printf '#!/bin/sh\necho 2019-01-01_00-00-00\n' >"$TMP/bin/date"
chmod +x "$TMP/bin/date"
: >"$TRACE"
reject backup
[[ ! -e "$STOPPED" && "$(tail -1 "$TRACE")" == 'start vaultwarden' ]]
rm "$TMP/bin/rsync"

: >"$TRACE"
export STATE=exited
restore
cmp "$TMP/snapshot/item" "$TMP/data/item"
export STATE=''
restore
[[ "$(grep -c '^ps ' "$TRACE")" == 2 && "$(wc -l <"$TRACE")" == 2 ]]

# Reserve a place for the current snapshot even if a prior clock was ahead.
base="$BACKUP_MNT/vaultwarden-backups"
mkdir "$base/manual-copy" "$base/2999-01-01_00-00-00" "$base/2018-01-01_00-00-00"
printf '#!/bin/sh\necho 2020-01-01_00-00-00\n' >"$TMP/bin/date"
VAULTWARDEN_BACKUP_KEEP=1 backup
cmp "$TMP/data/item" "$base/latest/item"
[[ -d "$base/manual-copy" && -d "$base/2999-01-01_00-00-00" && ! -d "$base/2018-01-01_00-00-00" ]]
[[ "$(wc -l <"$TRACE")" == 5 ]]
printf 'changed again\n' >"$TMP/data/item"
reject backup
cmp "$TMP/snapshot/item" "$base/latest/item"
echo 'PASS: Vaultwarden backup and restore require a known Compose state'
