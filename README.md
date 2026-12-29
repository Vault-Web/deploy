# Vault Web Deploy

Deployment repository for Vault Web with Docker Compose and service submodules.

> Security note: all domains, IPs, usernames, UUIDs, and secrets in this README are examples and must be replaced for real deployments.

## Included Services

The deployment checkout pins four service repositories.

- [`services/vault-web`](./services/vault-web)
- [`services/cloud-page`](./services/cloud-page)
- [`services/server-docs`](./services/server-docs)
- [`services/vault-habits`](./services/vault-habits)

Vaultwarden runs from the image pinned in the full-stack Compose file.

Main compose files:

- [`docker-compose.deploy.yml`](./docker-compose.deploy.yml) (full stack)
- [`docker-compose.db.yml`](./docker-compose.db.yml) (DB only)

## Production Architecture (Current)

This repository is deployed with this security model:

1. App containers run internally (HTTP only).
2. Frontend binds to localhost only (`127.0.0.1:8080`) and is not directly public.
3. Headscale Caddy (`/opt/headscale`) terminates public TLS on `443`.
4. `vpn.example.com` stays public (required for Headscale/Tailscale control-plane).
5. `vault.example.com` has no public DNS record and resolves only inside VPN via Split-DNS to `100.64.0.10`.
6. `passwords.example.com` follows the same VPN-only pattern and proxies to Vaultwarden.
7. Headscale Caddy proxies `vault.example.com` to `deploy-frontend-1:80`.
8. Headscale Caddy proxies `passwords.example.com` to `vaultwarden:80`.
9. Database/admin ports must bind to loopback; pgAdmin is an opt-in `admin` profile.
10. Vault user data and Vaultwarden backups run daily to an external disk using incremental snapshots.

Result:

- `vault.example.com` stays HTTPS and secure-context capable.
- `passwords.example.com` stays HTTPS for the Vaultwarden web vault and Bitwarden clients.
- non-VPN users cannot resolve or reach Vault Web.
- Headscale login endpoint remains reachable as designed.

## Prerequisites

- Debian/Ubuntu server with Docker Engine and Compose plugin. Review the
  [loopback requirements for engines older than 28](docs/admin-port-migration.md#prerequisites-and-backups).
- `git`, `openssl`, `dnsmasq`, `python3` (deployment port preflight)
- DNS:
  - `vpn.example.com` -> server public IP
  - `vault.example.com` -> no public A/AAAA record (resolved only via Split-DNS in VPN)
  - `passwords.example.com` -> no public A/AAAA record (resolved only via Split-DNS in VPN)
- Router forwards `80/tcp` and `443/tcp` to server

## 1) Deploy Stack

For a new installation, clone the pinned services and prepare the environment.
For an existing installation, see [Update the stack](#update-the-stack).

```bash
cd /opt &&
  git clone --recurse-submodules https://github.com/Vault-Web/deploy.git &&
  cd /opt/deploy &&
  cp -n .env.example .env
```

Set required values in `/opt/deploy/.env`:

- `FRONTEND_PORT=127.0.0.1:8080`
- `POSTGRES_PORT=127.0.0.1:5433`
- `PGADMIN_PORT=127.0.0.1:8081` (only used with `--profile admin`)
- `VAULTWARDEN_PUBLIC_URL=https://passwords.example.com`
- `VAULTWARDEN_DATA_DIR=/data/vaultwarden`
- a strong DB password and independent values for `JWT_SECRET`, `JWT_REFRESH_SECRET`,
  and `JWT_MEDIA_SECRET`. Run `openssl rand -hex 32` separately for each signing
  key and save the values only in the private `.env` file.
- an Argon2id `VAULTWARDEN_ADMIN_TOKEN`
- a separate `VAULT_HABITS_NICEGUI_SECRET` and the
  [Habits and portal URLs](#runtime-external-links). Leave `VAULT_HABITS_URL`
  empty until you have a working route to Habits.
- private pgAdmin credentials if enabling the `admin` profile
- an existing directory for `CLOUD_HOST_ROOT`. The user-file backup job
  defaults to `/data/vault-users`. If you keep the example Cloud path
  `/srv/vault-web/cloud-root` or use another location, set
  [`VAULT_USERS_SOURCE`](docs/backups.md#opt-in-rollout-and-rollback)
  to that directory before enabling file backups.

### Upgrading signing keys and the database

If an existing deployment used signing keys from an older example file, replace
all three keys in one maintenance window and recreate Vault Web, Cloud Page, and
Vault Habits together. Existing Vault Web sessions and media links will need to
be renewed after the rotation.

When upgrading an existing Vault Web database to the first release that uses
Flyway, take a verified backup and follow the [backend migration guide](https://github.com/Vault-Web/vault-web/blob/main/backend/README.md#database-migrations).
Set `VAULT_WEB_FLYWAY_BASELINE_ON_MIGRATE=true` in `.env` only for the first
startup against the verified legacy Vault Web schema. After successful startup,
remove the setting. Fresh databases use the default `false` setting.

### Vaultwarden admin token

After setting the signing keys, generate the admin token hash with the
Vaultwarden image from this checkout. The command runs without the live
Vaultwarden data directory.

```bash
cd /opt/deploy &&
  image=$(docker compose -f docker-compose.deploy.yml config --images vaultwarden) &&
  docker run --rm -it "$image" /vaultwarden hash --preset owasp
```

Place the resulting PHC string in `.env` as a single-quoted value. Keep
`VAULTWARDEN_SIGNUPS_ALLOWED=false` for normal operation; temporarily set it to
`true` only while creating the first account, then set it back to `false` and
recreate the container.

### Start the stack

Use the [startup script](scripts/deploy-up.sh) to check port bindings before
starting the services. If it fails, correct the configuration and retry.

```bash
cd /opt/deploy &&
  bash scripts/deploy-up.sh &&
  docker compose -f docker-compose.deploy.yml ps -a
```

Before using Cloud Page, complete [Cloud Page user root mapping](#8-cloud-page-user-root-folder-mapping)
for each account. Login alone does not assign a Cloud storage directory.

The startup and update scripts check effective Compose bindings, including shell
overrides and the optional admin profile. Bare ports and wildcard bindings
block startup. For direct Compose commands, run the preflight explicitly as
shown below. See [port migration and rollback](docs/admin-port-migration.md)
for existing installations and DB-only deployments.

### Runtime external links

The frontend writes `runtime-config.local.js` when the container starts.
Use these settings in `/opt/deploy/.env` to keep the links and their
destinations in sync.

| Setting | Destination |
| --- | --- |
| `VAULTWARDEN_PUBLIC_URL` | Vaultwarden's HTTPS origin. Compose also sets Vaultwarden's `DOMAIN` to this value. The portal sends no Vault Web token to Vaultwarden. |
| `VAULT_HABITS_URL` | Your Habits HTTPS origin plus `/vault-web-login`. The portal forwards the sign-in token to this endpoint. An empty value omits the link. |
| `VAULT_HABITS_LOGIN_URL` | The portal login page with `?externalLink=Habits`. Habits redirects users here to sign in. |
| `VAULT_WEB_HOME_URL` | The portal origin for the return link in Habits. |

The [Caddy](#2-headscale-caddy-routing) and [split DNS](#3-split-dns-central-production-path)
examples below cover the portal and Vaultwarden. To enable the Habits link,
first configure a separate VPN-only HTTPS hostname for `vault-habits:8080`
on the deployment network. Check that the hostname reaches your Habits
instance from an enrolled client before enabling sign-in.

If you changed only the settings above on a running stack, apply them to
all three services without rebuilding the images.

```bash
cd /opt/deploy &&
  python3 scripts/check-admin-ports.py &&
  docker compose -f docker-compose.deploy.yml up -d --no-deps frontend vaultwarden vault-habits
```

Reload the portal and check each configured link. If you use Gatus, update
the [monitoring URLs](monitoring/gatus/gatus.env.example) separately.

## 2) Headscale Caddy Routing

Connect Headscale Caddy container to deploy network (one-time):

```bash
cd /opt/headscale
docker network connect deploy_default headscale-caddy 2>/dev/null || true
```

Configure `/opt/headscale/Caddyfile`:

```caddy
{
  email {$LETSENCRYPT_EMAIL}
}

vpn.example.com {
  reverse_proxy headscale:8080
}

vault.example.com {
  reverse_proxy deploy-frontend-1:80
}

passwords.example.com {
  reverse_proxy vaultwarden:80
}
```

Apply:

```bash
cd /opt/headscale
docker compose up -d --force-recreate caddy
docker network connect deploy_default headscale-caddy 2>/dev/null || true
docker compose logs --tail=200 caddy
```

Important:

- If you run `--force-recreate` again, reconnect `headscale-caddy` to `deploy_default` afterwards.
- If `dial tcp: lookup deploy-frontend-1 ... no such host` appears, the network attach step is missing.
- If Vaultwarden clients reject the server URL, verify that `passwords.example.com`
  has a valid HTTPS certificate and that `VAULTWARDEN_PUBLIC_URL` matches it.

### Preserve client IPs for Vault Web rate limits

The default Vault Web budget holds 150 requests per client IP and refills at
150 requests per minute. Sign-in and session refresh also have separate budgets
that hold and refill 5 and 15 requests per minute, respectively. Every request
still counts toward the global budget.

When upgrading to a Vault Web backend with trusted proxy support, configure the
proxy chain before rolling out the new backend. By default, Vault Web ignores
forwarded headers and groups clients that connect through the same proxy into
one IP bucket.

For this Caddy → nginx → Vault Web topology, give Caddy and nginx stable container
addresses and list only those addresses in `VAULT_WEB_INTERNAL_PROXIES`. For example,
if their actual addresses are `172.30.8.10` and `172.30.8.11`, set:

```dotenv
VAULT_WEB_FORWARD_HEADERS_STRATEGY=native
VAULT_WEB_INTERNAL_PROXIES='172[.]30[.]8[.](10|11)'
```

Caddy, as the edge proxy, must discard client-supplied forwarding data before adding
the address it observed. nginx appends the Caddy peer address. Keep the backend
unpublished and restrict access to the edge path. Update the allowlist if the proxy
addresses change.

## 3) Split-DNS (central, production path)

On server (`root`):

```bash
cat >/etc/dnsmasq.d/10-headscale-splitdns.conf <<'EOF'
bind-dynamic
interface=tailscale0
listen-address=127.0.0.1,100.64.0.10
no-resolv
address=/vault.example.com/100.64.0.10
address=/passwords.example.com/100.64.0.10
server=1.1.1.1
server=1.0.0.1
cache-size=10000
EOF

dnsmasq --test
systemctl restart dnsmasq
ss -lupn | grep ':53'
dig +short vault.example.com @127.0.0.1
dig +short vault.example.com @100.64.0.10
```

Set Headscale DNS in `/opt/headscale/config/config.yaml`:

```yaml
dns:
  magic_dns: true
  base_domain: vpn.internal
  override_local_dns: true
  nameservers:
    global:
      - 1.1.1.1
      - 1.0.0.1
    split:
      example.com:
        - 100.64.0.10
  extra_records:
    - name: vault.example.com
      type: A
      value: "100.64.0.10"
    - name: passwords.example.com
      type: A
      value: "100.64.0.10"
```

Apply:

```bash
cd /opt/headscale
docker compose restart headscale
```

Client reconnect (example Linux laptop):

```bash
sudo tailscale up --reset --login-server=https://vpn.example.com --accept-dns=true
sudo resolvectl flush-caches
dig +short vault.example.com
```

## 4) Firewall Hardening

Review the host's current rules before changing them. Preserve the active
administration path and rules for other services. For UFW, inspect both
the current status and the configured rules.

```bash
sudo ufw status verbose
sudo ufw show added
```

For this setup, allow the Caddy entry points on TCP 80 and 443 and restrict
other inbound traffic to the services and management paths you need. Check the
actual SSH port before applying a default deny policy. Keep a second session
open to test administrative access.

Docker-published ports can bypass UFW. Keep the frontend, Postgres and pgAdmin
host binds on loopback. For an existing installation, follow the
[port migration and rollback plan](docs/admin-port-migration.md) first.

pgAdmin is disabled by default. To start it locally on the full stack, run

```bash
cd /opt/deploy &&
  python3 scripts/check-admin-ports.py &&
  docker compose -f docker-compose.deploy.yml --profile admin up -d pgadmin
```

For remote administration use an SSH tunnel such as
`ssh -L 8081:127.0.0.1:8081 operator@server`. When finished, stop pgAdmin
from the same deployment directory with
`docker compose -f docker-compose.deploy.yml --profile admin stop pgadmin`.

The old `DOCKER-USER --dport 8081/5433/8080` examples were ineffective: Docker
DNAT changes the destination to the container port before that chain. Do not flush
shared firewall chains. If an operator deliberately needs non-loopback publication,
their firewall policy must account for original destinations (conntrack) and IPv6;
that is outside the default VPN-first setup.

## 5) Verification Checklist

Server:

```bash
ss -tulpen | grep -E ':80|:443|:8080|:8081|:5433'
docker compose -f /opt/deploy/docker-compose.deploy.yml ps
docker compose -f /opt/headscale/docker-compose.yml ps
curl -vk https://vpn.example.com
dig +short vault.example.com
dig +short passwords.example.com
curl -vk https://vault.example.com
curl -vk https://passwords.example.com/alive
```

Expected:

- `docker compose ps` shows the Vault Web and Cloud Page backends, Server Docs,
  and frontend as healthy. Compose starts nginx after the three upstreams pass
  their internal HTTP probes. The backend probes require a successful database
  lookup from inside each container.
- Postgres is bound only to `127.0.0.1:5433`; pgAdmin is absent unless explicitly
  enabled, then bound only to `127.0.0.1:8081`. Check actual Docker bindings too,
  since `ss` alone may not show ports when Docker's userland proxy is disabled.
- From a separate public/LAN/VPN client, connections to the server's ports 5433
  and 8081 fail (check IPv4 and IPv6); VPN application HTTPS access still works.
- `vpn.example.com` responds from Caddy/Headscale.
- `vault.example.com` from VPN client resolves to `100.64.0.10` and returns `200`.
- `passwords.example.com` from VPN client resolves to `100.64.0.10` and Vaultwarden `/alive` returns `200`.
- `vault.example.com` from public resolver (for example `dig +short vault.example.com @1.1.1.1`) returns no record.
- `passwords.example.com` from public resolver returns no record.

Browser on VPN device at `https://vault.example.com`:

- `window.isSecureContext` -> `true`
- `!!globalThis.crypto?.subtle` -> `true`

## 6) Vaultwarden Operations

Vault-Web previously included an experimental in-house password manager. The
deployment now uses Vaultwarden instead, because password management should rely
on a mature Bitwarden-compatible client/server rather than custom portal code.
Before removing an existing production password-manager database from backups,
export any real entries that still need to be retained.

Vault-Web should link users to Vaultwarden; it must not receive Vaultwarden
master passwords, embed the web vault in an iframe, or forward Vault-Web tokens
to Vaultwarden.

Important operating rules:

- use the dedicated HTTPS origin in `VAULTWARDEN_PUBLIC_URL`;
- back up the full `VAULTWARDEN_DATA_DIR` before going live;
- keep `VAULTWARDEN_SIGNUPS_ALLOWED=false` after the first account exists;
- keep `SHOW_PASSWORD_HINT=false`;
- store `VAULTWARDEN_ADMIN_TOKEN` as an Argon2id PHC hash, not plaintext;
- keep `/admin` reachable only to operators who know the admin token.

### Vaultwarden Backups

Vaultwarden stores its database, attachments, sends, and RSA key files under
`/data`. In this deployment, that is the host directory from
`VAULTWARDEN_DATA_DIR`. Losing that directory means losing the password vaults,
so test backup and restore before onboarding users.

Keep both scripts and [their shared helper](scripts/vaultwarden-common.sh)
in the deployment's `scripts/` directory. They use `flock` from util-linux
to allow one Vaultwarden backup or restore per deployment at a time.
Both scripts stop before copying if the Compose query fails or if the
container is paused, restarting or in an unexpected state.

The [backup script](scripts/backup-vaultwarden.sh) stops a running
`vaultwarden` container and checks again before copying the SQLite database
and its WAL files. It restarts the same container on exit, even if the copy
fails. A previously stopped service stays stopped. `VAULTWARDEN_BACKUP_KEEP`
defaults to five snapshots and must be a positive integer.
Retention only prunes timestamped snapshots older than the new backup.
If the clock moves backwards, check for future-dated snapshots separately.

Daily backup timer example:

```bash
cat >/etc/systemd/system/backup-vaultwarden.service <<'EOF'
[Unit]
Description=Incremental backup of Vaultwarden data

[Service]
Type=oneshot
WorkingDirectory=/opt/deploy
ExecStart=/opt/deploy/scripts/backup-vaultwarden.sh
EOF

cat >/etc/systemd/system/backup-vaultwarden.timer <<'EOF'
[Unit]
Description=Daily incremental backup timer for Vaultwarden (23:20)

[Timer]
OnCalendar=*-*-* 23:20:00
Persistent=true

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now backup-vaultwarden.timer
systemctl start backup-vaultwarden.service
```

The [restore script](scripts/restore-vaultwarden.sh) replaces the destination
tree, including deleting files missing from the snapshot. Before restoring
an existing installation, pause scheduled backups, mount the backup disk,
verify the selected snapshot and preserve the current data separately.
If the restore fails, leave the service stopped and inspect the failure.
For an existing container, run the following in a maintenance window.

```bash
cd /opt/deploy &&
  docker compose -f docker-compose.deploy.yml stop vaultwarden &&
  scripts/restore-vaultwarden.sh /mnt/backup5tb/vaultwarden-backups/latest &&
  docker compose -f docker-compose.deploy.yml start vaultwarden
```

Verify access to the restored vault before resuming the backup timer.

## 7) Daily Incremental Backup of `/data/vault-users` (23:30)

### Backup strategy

- Snapshot-like backups using `rsync --link-dest` (incremental with hardlinks).
- By default the user-file and PostgreSQL jobs each keep five completed
  snapshots, including `latest`.
  See [retention and migration](docs/backups.md#opt-in-rollout-and-rollback)
  for `BACKUP_KEEP` and exceptions after clock changes.
- The user-file job updates `latest` only after a successful restore check.
- The backup job mounts the disk if necessary and unmounts only a mount it created.
- Each new snapshot contains `data/`, a SHA-256/metadata manifest and `COMPLETE`.
  Existing flat snapshots remain readable and are retained during migration.
- Every user-file backup makes an independent copy in temporary storage and compares
  contents, paths, symlink targets, ownership and permissions with the source manifest.
  A weekly job repeats this drill to detect later disk corruption.

### One-time setup (server root)

In a root shell, identify the existing ext4 backup filesystem with `lsblk -f`.
Check `/etc/fstab` for both its UUID and the intended mount point. Resolve any
conflicting entries first. If neither is configured, add one entry, replacing
`<uuid>` with the filesystem UUID.

```fstab
UUID=<uuid> /mnt/backup5tb ext4 defaults,nofail 0 0
```

For mounts only during backup runs, add `noauto` to the options and omit
`x-systemd.automount`.

```bash
set -euo pipefail
MNT="/mnt/backup5tb"
apt-get update
apt-get install -y rsync python3 util-linux gzip findutils
mkdir -p "${MNT}"
systemctl daemon-reload
mountpoint -q "${MNT}" || mount "${MNT}"
findmnt --mountpoint "${MNT}" --output SOURCE,FSTYPE,UUID,TARGET
```

Confirm the mounted UUID matches the intended disk before starting the jobs.
For on-demand mounts, unmount the disk after this check only if you mounted
it for setup. Preserve existing backups. Do not reformat the disk or change
its filesystem type in fstab. See the [filesystem requirements](docs/backups.md#scope-and-prerequisites)
before migrating to a separate disk.

Review [backup rollout and recovery](docs/backups.md) before replacing an
existing timer. Install the tracked jobs and run each service once.

```bash
install -m 0644 /opt/deploy/scripts/systemd/{backup-vault-users,verify-vault-users,backup-postgres}.{service,timer} /etc/systemd/system/
systemctl daemon-reload
for unit in backup-vault-users verify-vault-users backup-postgres; do
  systemctl start "$unit.service"
  systemctl show "$unit.service" -p Result -p ExecMainStatus
done
```

The services are `Type=oneshot`. Look for `Result=success` and
`ExecMainStatus=0` for all three before enabling the timers.

```bash
systemctl enable --now backup-vault-users.timer verify-vault-users.timer backup-postgres.timer
```

### Run immediate test backup

To repeat a single job later, start its service and check the journal.

```bash
systemctl start backup-vault-users.service
systemctl show backup-vault-users.service -p Result -p ExecMainStatus
journalctl -u backup-vault-users.service -n 80 --no-pager
```

Monitor all three units. Configure the optional heartbeat below on verification
and PostgreSQL services as well, using separate monitor UUIDs.

### Restore procedure (manual)

Follow [Recover user files](docs/backups.md#recover-user-files) to stage and
verify the selected snapshot before changing live storage. The guide also
covers legacy flat snapshots.

The separate 23:45 PostgreSQL job uses the server's `pg_dumpall` for both
application databases and roles. Follow the [PostgreSQL restore rehearsal](docs/backups.md#postgresql-restore-rehearsal-and-incident-recovery)
to test these sensitive archives on an isolated cluster.

### Backup troubleshooting

- `rsync: command not found`:
  - `apt-get install -y rsync`
- `Unit backup-vault-users.service not found`:
  - recreate `/etc/systemd/system/backup-vault-users.service`, then `systemctl daemon-reload`
- `target is busy` on unmount:
  - check with `lsof +f -- /mnt/backup5tb` and `fuser -vm /mnt/backup5tb`
- `hdparm -C /dev/sdc` shows `unknown`:
  - common on USB enclosures; backup still works.

## 8) Cloud Page User Root Folder Mapping

`CLOUD_HOST_ROOT` is mounted as `/host-cloud` in the Cloud Page container.
For example, with `CLOUD_HOST_ROOT=/data/vault-users`, the host directory
`/data/vault-users/alice` is visible there as `/host-cloud/alice`. The Cloud
database's `users.root_folder_path` must contain the **container-visible** path,
not the host path. Each account needs its own directory and Cloud user record;
do not point two users at the same directory or at the shared `/host-cloud` root.

### Assign a new user's root

1. Confirm the account already has exactly one matching record in the **Cloud**
   database (`POSTGRES_DB_CLOUD`, not the core `POSTGRES_DB_VAULT`). If it is
   missing or ambiguous, resolve account provisioning first; do not invent IDs
   or copy a core user row into Cloud.
2. Create the directory on the host. For the example mapping above:

   ```bash
   sudo mkdir -p /data/vault-users/alice
   ```

   Use the ownership/permissions required by the deployed Cloud container and
   any existing Syncthing setup. Verify Cloud can read and write this directory;
   do not grant world-writable permissions or recursively change other users' data.
3. Open an administrative `psql` session in the Cloud database. From `/opt/deploy`:

   ```bash
   docker compose -f docker-compose.deploy.yml exec db sh -c 'exec psql -X -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d cloud_db'
   ```

   Replace `cloud_db` with your configured `POSTGRES_DB_CLOUD` value if different.
   The `db` service receives `POSTGRES_USER`, but not `POSTGRES_DB_CLOUD`, so the
   database name is supplied explicitly. Do not paste database passwords
   into shell commands or logs.
4. Inspect the row and record its existing path privately before updating it.
   Replace `alice` with the intended username. In the same `psql` session:

   ```sql
   BEGIN;
   SELECT id, username, root_folder_path
   FROM users WHERE username = 'alice' FOR UPDATE;

   UPDATE users
   SET root_folder_path = '/host-cloud/alice'
   WHERE username = 'alice'
     AND (root_folder_path IS NULL OR root_folder_path = '')
   RETURNING id, username, root_folder_path;
   ```

   Continue with `COMMIT;` only if the inspected account is unique and the update
   reports exactly `UPDATE 1` with the intended path; otherwise use `ROLLBACK;`
   and investigate. The guard intentionally leaves existing mappings untouched.
   Quote SQL string values correctly when adapting the example.

For an already configured account, changing the path redirects access to its
files; it does not move them. Back up the Cloud database and user files, record
the previous mapping and coordinate filesystem changes before any reassignment.
If a new assignment is wrong, stop Cloud operations for that account and restore
the recorded previous mapping in a reviewed transaction. Preserve any files
written in the new directory for reconciliation; do not delete them as rollback.

Wrong (causes "Root folder does not exist..."):

- `/alice`
- `/data/vault-users/alice`

Quick checks:

```bash
ls -ld /data/vault-users /data/vault-users/alice
docker compose -f /opt/deploy/docker-compose.deploy.yml exec cloud-page-backend ls -ld /host-cloud /host-cloud/alice
```

Path consistency reference:

- host storage path: `/data/vault-users/<user>`
- Cloud Page container-visible path: `/host-cloud/<user>`
- Syncthing user container-visible path: `/vault-user`

### Setup checklist

- [ ] `db` is healthy and Cloud connects to `POSTGRES_DB_CLOUD` without database errors.
- [ ] The intended Cloud user row has its own `/host-cloud/<user>` path; that
      directory exists and is readable/writable from `cloud-page-backend`.
- [ ] Core and Cloud receive the same configured `JWT_SECRET` through Compose.
      Compare configuration privately; do not print secrets or rotate keys as a setup test.
- [ ] From the VPN, sign in and open Cloud through the normal HTTPS portal.
      `/cloud-api/` must reach Cloud's `/api/` routes through nginx, not the SPA shell.
- [ ] Upload and download a small disposable file as that user, then remove it
      through the UI; confirm another user's files are not visible.

This is a manual setup runbook. A future helper can automate these checks and
the guarded assignment without becoming a full installer.

## 9) Daily Operations

### First rollout of the non-root Vault Web backend

For an existing install, stop `vault-web-backend` before the first rollout and
back up its `vault-web-uploads` volume. Bring the full Compose stack up so the
`vault-web-uploads-init` job can update ownership of the volume root and the
profile-picture tree to UID/GID `10001`. The job preserves file contents and
ordinary access modes. After backing up the stopped backend's volume, run:

```bash
cd /opt/deploy &&
  python3 scripts/check-admin-ports.py &&
  docker compose -f docker-compose.deploy.yml up -d --build --wait &&
  docker compose -f docker-compose.deploy.yml restart frontend &&
  docker compose -f docker-compose.deploy.yml ps -a
```

Confirm that the initializer exited with code zero and an existing profile
picture still loads. The frontend restart refreshes nginx's backend addresses.

### Update the stack

Before updating, record the deployment revision and service pins, check
for local changes and verify your backups. Review the target revision for
[signing key and Flyway changes](#upgrading-signing-keys-and-the-database),
[port migration](docs/admin-port-migration.md)
and the [first non-root rollout](#first-rollout-of-the-non-root-vault-web-backend).
Handle any required migration in a maintenance window before routine updates.

For a routine update, run the [update script](scripts/deploy-pull.sh) from
the existing checkout. It pulls with `--ff-only`, checks out the pinned service
revisions and checks the port bindings before attempting an image pull and
rebuilding the stack. A failed image pull does not stop the build.

```bash
cd /opt/deploy &&
  bash scripts/deploy-pull.sh &&
  docker compose -f docker-compose.deploy.yml ps -a
```

The script starts services in the background. Check the status of each
service and complete the [verification checklist](#5-verification-checklist).
If a step fails, inspect the checkout and service logs before retrying.

Before rolling back to a Cloud Page version without per-link guest permissions,
revoke folder links created or granted new guest permissions after the update.
The older backend can apply its default access to those links.

Logs:

```bash
docker compose -f /opt/deploy/docker-compose.deploy.yml logs -f frontend
docker compose -f /opt/deploy/docker-compose.deploy.yml logs -f vault-web-backend
docker compose -f /opt/deploy/docker-compose.deploy.yml logs -f vaultwarden
docker compose -f /opt/headscale/docker-compose.yml logs -f caddy
```

### Test the Compose stack locally

Initialize the submodules, then run the smoke test from the Deploy checkout.

```bash
git submodule update --init --recursive
bash scripts/tests/compose_smoke.sh
```

The smoke test builds the checked-out services with the production Compose file
and starts them in a disposable project. It uses test-only configuration, its own
storage and an ephemeral loopback nginx port. It requires a local Docker daemon
with Compose 2.24.4 or newer and Python 3.

Through nginx, the test covers documentation, login, an authenticated dashboard
request, Cloud file upload and download, Cloud PDF preview and range requests,
profile picture routing, the WebSocket upgrade and a password-protected Secure
Send PDF. It checks that the guest host rejects private routes, revoked links
stop working, and uploaded files survive replacement of the app containers.
Deploy CI tests the submodule revisions proposed by a pull request with fresh data.

Deploy CI also checks the public share page in Chromium with a phone viewport.
It exercises password retry, PDF preview and download, folder previews for PDF,
text and images, revoked links, and denial of private routes through nginx.
To include this check locally, run the following in an activated Python virtual
environment.

```bash
python3 -m pip install 'playwright==1.64.1'
python3 -m playwright install --with-deps --no-shell chromium
bash scripts/tests/compose_smoke.sh --browser
```

## 10) Syncthing User Sync (Optional)

After [mapping each Cloud Page account to its own directory](#8-cloud-page-user-root-folder-mapping),
follow the [Syncthing setup guide](https://github.com/Vault-Web/server-docs/blob/main/syncthing/runbooks/01-vault-users-syncthing.md).
It uses the active Cloud Page mount to locate the same files for each user.

## 11) Known Pitfalls

- `dial tcp: lookup frontend ... no such host` or `deploy-frontend-1 ... no such host` in headscale-caddy logs:
  - missing Docker network connection (`deploy_default` not attached to `headscale-caddy`).
- `ERR_SSL_PROTOCOL_ERROR` on `vault.example.com`:
  - Caddy route broken, certificate pending, or wrong reverse proxy target.
- Bitwarden clients keep using `bitwarden.com`:
  - choose the self-hosted/server URL option and enter `https://passwords.example.com`.
- Vaultwarden account creation is visible after onboarding:
  - set `VAULTWARDEN_SIGNUPS_ALLOWED=false` and recreate the container.
- `vault.example.com` resolves to public IP on VPN client:
  - Split-DNS not applied on client; reconnect with `--accept-dns=true` and flush resolver cache.
- `Invalid CORS request`:
  - backend CORS allowlist/pattern does not include current frontend origin.
- WebCrypto unavailable:
  - app opened via plain HTTP or insecure context.

## 10) Independent Runtime Monitoring (Gatus + Heartbeats)

Gatus runs as a **host-level systemd service**, not in `docker-compose.deploy.yml`. This keeps monitoring independent from the application stack: a Compose outage does not also take down the monitor.

### Network and privacy model

- Install Gatus on the deployment host (or another independent host) and keep its dashboard bound to `127.0.0.1:8082`. Access it with an SSH tunnel (`ssh -L 8082:127.0.0.1:8082 <server>`) or an authenticated VPN-only proxy.
- The monitoring host must have the same VPN connectivity and Split-DNS access as a normal user for VPN-only endpoints. For example, `vault.example.com` should resolve to the VPN address on that host.
- Do not add public DNS records, firewall openings, or public port forwards for VPN-only services just to make a check pass.
- Configure every endpoint with the URLs users actually visit through the frontend/reverse proxy. Do not point checks at Docker-only service names or internal container ports.

### Install Gatus

From the repository root on the server:

```bash
cd /opt/deploy
sudo GATUS_VERSION=v5.15.0 ./monitoring/gatus/install.sh
sudoedit /etc/gatus/gatus.env
```

Set the URLs in `/etc/gatus/gatus.env`. The example file is [monitoring/gatus/gatus.env.example](./monitoring/gatus/gatus.env.example). It includes the user-facing Vault Web and Cloud Page UI URLs, a Cloud Page backend probe, Vaultwarden, Vault Habits and the WebSocket route `wss://vault.example.com/ws-chat`, matching `docker/nginx/default.conf`. Replace every example host with the real route in your installation.

The Cloud Page backend probe deliberately requests a nonexistent Secure Send token through `/cloud-api/public/secure-sends/<probe-token>/meta`. A healthy backend returns the expected `404` response body `Secure Send link is unavailable`; this proves the request reached the Cloud Page application rather than merely receiving Angular's SPA shell. If the backend or its database is unavailable, the expected status/body check fails.

To verify the backend monitor on the deployment host, stop only the Cloud Page backend and wait for the next Gatus interval:

```bash
cd /opt/deploy
sudo docker compose -f docker-compose.deploy.yml stop cloud-page-backend
# The "Cloud Page backend" endpoint should become unhealthy.
sudo docker compose -f docker-compose.deploy.yml start cloud-page-backend
```

After the backend is healthy again, Gatus should report the endpoint as healthy on a subsequent check.

Enable the service:

```bash
sudo systemctl enable --now gatus
sudo systemctl status gatus --no-pager
sudo journalctl -u gatus -n 100 --no-pager
# From your workstation, open an SSH tunnel:
ssh -L 8082:127.0.0.1:8082 <server>
# Then visit http://127.0.0.1:8082 in your browser.
```

Gatus restarts on failure and runs checks every minute. A failed condition marks the endpoint unhealthy. Review the Gatus status page/logs and investigate the affected reverse proxy, VPN/DNS route or application. Do not expose private services to the public internet to satisfy a check.

### Optional external host and backup heartbeats

Create separate monitors at [healthchecks.io](https://healthchecks.io/) for host uptime and the backup job. Keep generated UUIDs secret. The scripts in [monitoring/healthchecks](./monitoring/healthchecks) are no-ops when their UUID environment variable is absent, so this integration remains optional.

Create `/etc/default/vault-web-heartbeats` with mode `0600` and set:

```bash
HC_HOST_UUID=replace-with-host-check-uuid
HC_BACKUP_UUID=replace-with-backup-check-uuid
```

Install the host timer using the example units:

```bash
sudo install -m 0755 /opt/deploy/monitoring/healthchecks/host-heartbeat.sh /usr/local/sbin/vault-web-host-heartbeat
sudo install -m 0644 /opt/deploy/monitoring/healthchecks/host-heartbeat.service.example /etc/systemd/system/vault-web-host-heartbeat.service
sudo install -m 0644 /opt/deploy/monitoring/healthchecks/host-heartbeat.timer.example /etc/systemd/system/vault-web-host-heartbeat.timer
sudo systemctl daemon-reload
sudo systemctl enable --now vault-web-host-heartbeat.timer
```

For backup monitoring, install the hook and attach it to the existing systemd backup service with an `ExecStartPost` drop-in. systemd runs `ExecStartPost` only after the backup command exits successfully, so failed backups never send a success heartbeat:

```bash
sudo install -m 0755 /opt/deploy/monitoring/healthchecks/backup-heartbeat.sh /usr/local/sbin/vault-web-backup-heartbeat
sudo install -d -m 0755 /etc/systemd/system/backup-vault-users.service.d
sudo tee /etc/systemd/system/backup-vault-users.service.d/healthchecks.conf >/dev/null <<'EOF'
[Service]
EnvironmentFile=/etc/default/vault-web-heartbeats
ExecStartPost=/usr/local/sbin/vault-web-backup-heartbeat
EOF
sudo systemctl daemon-reload
```

The required `EnvironmentFile` passes `HC_BACKUP_UUID` from `/etc/default/vault-web-heartbeats` into the hook. The hook runs after the existing backup script, including its retention and verification steps. Do not call it at backup start: a later backup failure must not be reported as success. Test the configured path with a successful backup run, then confirm the backup monitor's last-ping time updates in healthchecks.io. Set its grace period longer than the normal backup duration; missed pings trigger its configured email/webhook alerts.

### Troubleshooting

- **All VPN endpoints fail:** check VPN connectivity and Split-DNS (`getent hosts vault.example.com`).
- **One endpoint fails:** open the same user-facing URL from a VPN client and inspect proxy/application logs; confirm the expected HTTP status.
- **WebSocket fails:** verify the route supports an HTTP Upgrade handshake and `/ws-chat` matches the frontend proxy.
- **Heartbeat is late:** inspect the systemd timer/service, outbound HTTPS connectivity and UUID configuration.
