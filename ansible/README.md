# Ansible

Configures the hosts outside Kubernetes. All of them run UTC.

| Group | Host | Roles |
| --- | --- | --- |
| `vps` | `gw0` over Tailscale (user `tansanrao`) | ssh_access, common, firewall, wireguard, acme_certificate, haproxy, gatus, monitoring_agent |
| `connector` | `connector0` over Tailscale (user `ubuntu`) | ssh_access, common, firewall, wireguard, haproxy, monitoring_agent |
| `nexus_kb` | `nexus-kb`, `10.10.40.23` (user `ubuntu`) | ssh_access, common, docker, nexus, cloudflared, monitoring_agent |
| `gitlab` | `gitlab0`, `10.10.40.24` port 2022 (user `ubuntu`) | ssh_access, common, firewall, haproxy, gitlab, monitoring_agent |

The VPS also runs `floating_ip`, which keeps GitLab's Floating IP on `eth0`.

The `common` role sets the hostname, timezone, chrony, unattended-upgrades and SSH hardening. Upgrades install from 07:00 UTC, and a host reboots at 08:30 UTC when an upgrade needs it. [ARCHITECTURE.md](../ARCHITECTURE.md) describes the VPS and connector traffic path.

## New VMs

OpenTofu creates the VMs on the NAS with cloud-init (see [opentofu/truenas/README.md](../opentofu/truenas/README.md)): Ubuntu 26.04, the inventory's address, and the `ubuntu` user with the `authorized_users` keys and passwordless sudo. `gitlab0` already listens for SSH on port 2022. The plays wait for cloud-init to finish, so run Ansible as soon as the VM answers on SSH.

## SSH access

`ssh_access` runs first in each `site.yml` play. It fetches `https://github.com/<user>.keys` for each GitHub user in [`authorized_users`](../authorized_users) and replaces the login account's `authorized_keys` with those keys. If the file is empty or a user returns no keys, the role stops before replacing the keys. Make sure your key is on GitHub under one of those users before a run, or the run locks you out.

For `gw0`, Ansible resolves the short name through Tailscale and checks the host key against `gw0.kiad.tansanrao.net`. The VPS accepts the managed keys only from Tailscale address ranges and disables direct root SSH. Use the Hetzner console for recovery.

For `connector0`, Ansible connects to the Tailscale name and uses the original LAN address only to look up the trusted SSH host key. On a rebuild, use the VM console to enroll the connector in Tailscale and verify its host key before applying the firewall. Confirm a fresh SSH session works over `tailscale0` before closing the console.

On a replacement gateway, verify the host key and enroll it in Tailscale first. Run `ansible-playbook gw0-admin.yml -e ansible_user=root` from this directory while bootstrap root SSH is available. Confirm `ansible vps -b -m command -a 'id -un'` returns `root` without the override before running `site.yml`.

Host-specific keys go in `ssh_access_extra_keys` in group or host vars.

Other accounts, such as root on the Ubuntu VMs, are left alone.

## gw0 firewalls

Manage the Cloud Firewall manually in the [Hetzner Console](https://console.hetzner.com/). Under **Resources**, attach it only to `gw0`. Leave outbound rules empty to allow outbound connections. Hetzner drops new inbound connections outside these rules unless another attached firewall allows them.

| Protocol | Port | Allowed sources | Purpose |
| --- | --- | --- | --- |
| TCP | 22 | Any IPv4 | GitLab SSH on the Floating IP |
| TCP | 80 | Any IPv4 and IPv6 | HTTP redirects and ACME validation |
| TCP | 443 | Any IPv4 and IPv6 | HTTPS |
| UDP | 51820 | Any IPv4 and IPv6 | WireGuard to `connector0` |
| ICMP | All | Any IPv4 and IPv6 | Diagnostics and path MTU discovery |

**Hetzner allows TCP 22 on both public IPv4 addresses.** Only the [host firewall](group_vars/vps.yml) distinguishes them. It redirects GitLab SSH on the Floating IP to HAProxy on port 10022 and accepts remote administrative SSH only on `tailscale0`. Keep the translated ports and monitoring ports out of the Cloud Firewall.

On a rebuild, keep inbound TCP 22 closed at Hetzner until the host firewall is active and a fresh Tailscale login with sudo works. Then enable the IPv4 rule and verify that GitLab SSH answers on the Floating IP while neither primary public address accepts SSH. Use the [Ansible firewall role](roles/firewall/templates/nftables.conf.j2) to reload rules without flushing Tailscale's chains.

## Monitoring

`monitoring_agent` installs Debian's `prometheus-node-exporter` and `systemd-journal-remote` on every host:

- node_exporter listens on `monitoring_agent_listen_address`, with the systemd collector for the units in `monitoring_agent_systemd_units` and `monitoring_agent_extra_systemd_units`. Prometheus in k8s0 scrapes it from `monitoring_prometheus_source` (`group_vars/all.yml`).
- `systemd-journal-upload` sends the journal to `monitoring_agent_journal_upload_url`. Its first start begins at the newest entry instead of uploading the whole journal. VictoriaLogs accepts uploads only from the addresses allowlisted in `kubernetes/apps/observability/victoria-logs/app/httproute.yaml`; add a new host there too.

gw0 has no route home, so connector0 relays for it. `10.10.50.21:9101` and `:9102` forward to gw0's node_exporter and HAProxy metrics. `connector_ipv4` in `group_vars/all.yml` sets the relay and exporter addresses and the source GitLab trusts on its PROXY ports.

connector0 sends its own journal and gw0's uploads to `journal.tansanrao.net:19532` over TLS. HAProxy accepts gw0's uploads over WireGuard at `10.200.0.2:9443` (`haproxy_logs_relay`). Before applying the connector configuration, check that local DNS resolves the journal hostname to `10.10.40.61` and that Envoy's `https-journald` listener has only `victoria-logs-edge` attached. Allow connector0 to reach TCP 19532 on that address from EDGE. Keep TCP 443 blocked there because it serves the internal apps.

## Commands

From the repository root:

```sh
task ansible:inventory
task ansible:syntax
task ansible:check
task ansible:apply
```

To target one host, run `ansible-playbook site.yml --limit <host> --diff` from this directory.

The controller uses Python 3.14, the newest version Ansible Core 2.21 supports. After changing the Python minor version, rebuild the Python tools:

```sh
mise install
mise install --force pipx:ansible-core pipx:makejinja
```

## Secrets

Each group's secrets are in `group_vars/<group>.sops.yml`, encrypted with the repository's age recipient. Edit them with `sops`.

Secrets in `group_vars/vps.sops.yml`, besides the WireGuard keys:

- `gatus_heartbeat_token`: the bearer token Alertmanager sends with its heartbeat. The same value is `GATUS_HEARTBEAT_TOKEN` in `kubernetes/apps/observability/kube-prometheus-stack/app/alertmanager-heartbeat.sops.yaml`; change both together.
- `gatus_pushover_token` and `pushover_user_key`: the Pushover application token Gatus sends with, and your user key.

The `acme_certificate` role gets one Let's Encrypt certificate for the names in `acme_certificate_domains` (`gw0.kiad.tansanrao.net` and `status.tansanrao.net`) with the HTTP-01 challenge, which needs a public DNS record for each name and port 80 open. The first name is the certificate name. When the list changes, the next apply reissues the certificate with the new names. certbot renews it from its systemd timer; its deploy hook writes `/etc/haproxy/certs/<name>.pem` and reloads HAProxy. Until the first issuance, HAProxy serves a 30-day self-signed placeholder.

`status.tansanrao.net` shows Gatus's UI publicly and read-only. HAProxy allows only `GET` and `HEAD` for that host, and blocks `/metrics`.

To rotate a WireGuard key pair, generate it with `wg genkey | tee key | wg pubkey > key.pub`. Put the private key in that host's file and the public key in the peer's file (`wireguard_vps_*` and `wireguard_connector_*`). Then apply both hosts.

## nexus-kb

The play requires Ubuntu 26.04 amd64 and waits for cloud-init to finish. Docker Engine, containerd, Buildx and Compose come from [Docker's apt repository](https://docs.docker.com/engine/install/ubuntu/). Use `sudo` for Docker.

The `nexus` role checks out `nexus_revision` from `group_vars/nexus_kb.yml` into `/opt/nexus/app` and builds images tagged with that revision. It then starts ParadeDB, runs migrations and starts the API, worker and web containers. The web listener binds to `127.0.0.1:8080` and PostgreSQL to `127.0.0.1:5432`. To reach the web listener from a workstation, use `ssh -N -L 8080:127.0.0.1:8080 ubuntu@10.10.40.23`.

The `cloudflared` role runs the Cloudflare tunnel `nexus-kb-prod`, which forwards `app.nexus-kb.com` to the web listener. It installs `cloudflared` from Cloudflare's apt repository and runs it from a systemd unit with the token in `/etc/cloudflared/token`. The tunnel's routes live in the Cloudflare dashboard, not here. The role is skipped when `nexus_app_enabled` is false, so a host being restored does not publish an empty app.

Mailing lists are mirrored with `grokmirror` every four hours from cron. `roles/nexus/files/grokmirror.conf` lists the ten mirrored Linux lists and excludes `/git/*`. `/opt/nexus/mainline.git` tracks Linux mainline. The old `/opt/nexus/lore/git` directory is kept offline as rollback data.

Secrets in `group_vars/nexus_kb.sops.yml`:

- `postgres_password`. Changing it does not change the password of an existing PostgreSQL role; change that in the database as well.
- `cloudflared_token`: the token of the `nexus-kb-prod` tunnel, from the Cloudflare dashboard. To rotate it, replace the value and rerun the play; the role restarts `cloudflared`.
- `admin_token`: 64 lowercase hex characters from `openssl rand -hex 32`. The API and worker receive it as `NEXUS_ADMIN_TOKEN`, and every `/api/v1/admin/` route requires it. To rotate it, change the value and rerun the play.

Deployments run under `/run/lock/nexus-grokmirror.lock`. The deploy script installs `/opt/nexus/nexus.env` and `/etc/default/nexus` (root, mode 0600), runs migrations and starts the stack. It then checks the public API, that the admin API rejects requests without a token, and that it accepts the token. There is no automatic rollback. If a deploy fails, check the containers and rerun the play.

Optional flags:

- `-e nexus_force_rebuild=true` rebuilds the application images without cache and recreates the server, worker and web containers. The database container is left alone.
- `-e nexus_app_enabled=false` is for first provisioning. It creates the database and images but starts no application containers and no cron job. It does not stop a running deployment.

Check mode fails on a fresh VM until the first apply has added Docker's apt repository.

### Restoring the database onto a new host

1. Apply with `nexus_app_enabled=false`.
2. Dump the source with PostgreSQL 18 `pg_dump -Fc`, using the ParadeDB version from the pinned Compose file. Don't copy a live data directory. Record checksums and table row counts.
3. While the dump transfers, run `grok-pull -c /opt/nexus/lore/grokmirror.conf` under the lock and clone Linux mainline as a bare repository at `/opt/nexus/mainline.git`. The role expects that repository to exist.
4. Restore into a new database created from `template0` with `pg_restore --exit-on-error --no-owner --no-acl`. Parallel restore (`-j`) cannot read stdin, so put the dump in `/opt/nexus/db`, which the database container sees as `/var/lib/postgresql`. Check row counts, migration checksums and search indexes, then drop the empty `nexus` database the first apply created and rename the restored one to `nexus`.
5. Run the normal play, then check `/healthz`, `/api/v1/mailing-lists` and search through the local listener.

Scheduled off-host backups for `nexus-kb` are not set up.

## gitlab0

The `gitlab` role installs the pinned `gitlab_version` of `gitlab-ee` from GitLab's apt repository and holds the package. To upgrade, follow GitLab's required upgrade stops, change `gitlab_version` one stop at a time and rerun the play. The role mounts the data disk at `/var/opt/gitlab`, adds a 4 GiB swap file, renders `/etc/gitlab/gitlab.rb`, and applies instance settings that live in the database (sign-ups off, private by default). Nightly `gitlab-backup` runs at 07:00 UTC and keeps two days of local backups.

HAProxy (`haproxy_role: forwards`) owns ports 22, 80 and 443 for direct clients and 10022, 10080 and 10443 for connector0; see `group_vars/gitlab.yml` and the GitLab section of [ARCHITECTURE.md](../ARCHITECTURE.md). Use `ssh -p 2022 ubuntu@10.10.40.24` for administration.

Secrets in `group_vars/gitlab.sops.yml`:

- `root_password`: the initial root password. Changing it later does not change the account.
- `gitlab_secrets_json`: `/etc/gitlab/gitlab-secrets.json`. A backup cannot be restored without it.
- `sshd_host_keys`: the `gitlab-sshd` host keys, so a rebuild keeps the same fingerprints.
- `smtp_username` and `smtp_password` (optional): Helo SMTP credentials. When present, GitLab sends mail through `smtp.helohq.com:587` with STARTTLS as `noreply@twicecooked.software`.
- `github_oauth` (optional): `{app_id, app_secret}` of the GitHub OAuth app. When present, the GitHub importer offers **Authorize with GitHub** instead of a personal access token. GitHub is not a sign-in option unless `gitlab_github_sign_in_enabled` is true, and it never creates accounts. The app's callback URL must be `https://code.twicecooked.software/users/auth`: an OAuth app has one callback URL, GitHub accepts redirects below it, and the importer returns to `/users/auth/-/import/github/callback` while sign-in uses `/users/auth/github/callback`.
- `garage` (optional): `{endpoint, access_key, secret_key}`. When present, the role uploads backups to `gitlab-backups` and moves the registry, artifacts, LFS, uploads, packages and Dependency Proxy to `gitlab-*` buckets on Garage, with every download proxied through GitLab.

The Garage key is named `gitlab0`. It has read and write, but not owner, on the ten `gitlab-*` buckets and cannot create buckets. Garage has no prefix policies, so a new bucket needs its own grant. It was created with the Garage admin API on `http://10.10.40.10:30190` (`/v2/CreateKey`, `/v2/CreateBucket`, `/v2/AllowBucketKey`). To rotate it, create a new key with the same grants, update `garage` in SOPS, rerun the play, then delete the old key.

### Restoring onto a new host

The play builds an empty instance. Repositories and PostgreSQL live on the data disk and come back only from a `gitlab-backup` tar. Everything in object storage stays in Garage and needs no restore, except that the registry's metadata (repositories, tags and manifests) lives in the `registry` PostgreSQL database, which the tar leaves out. Without it the registry answers "not found" for every image, although the layers are still in `gitlab-registry`, and `registry database import` cannot rebuild it, because a registry in database mode writes no repository paths to the bucket. `/usr/local/sbin/gitlab-registry-backup` dumps that database at 07:30 UTC to `gitlab-backups/registry/<timestamp>_registry.dump`. The backup must come from the same `gitlab_version`, and `gitlab_secrets_json` must be the file from when the backup was taken.

1. Run the play, then copy the tar from `gitlab-backups` in Garage (or `tank/migration/gitlab-backups` on the NAS) to `/var/opt/gitlab/backups/` and `chown git:git` it.
2. `gitlab-ctl stop puma && gitlab-ctl stop sidekiq`
3. `gitlab-backup restore BACKUP=<id>`, where `<id>` is the file name without `_gitlab_backup.tar`. Answer yes to both prompts.
4. `gitlab-ctl reconfigure && gitlab-ctl restart`
5. Restore the registry database from the dump taken nearest the backup tar. Copy it from `gitlab-backups/registry/` to gitlab0, then:

   ```sh
   gitlab-ctl stop registry
   sudo -u gitlab-psql /opt/gitlab/embedded/bin/psql -h /var/opt/gitlab/postgresql -d postgres \
     -c 'drop database registry' -c 'create database registry owner registry'
   sudo -u gitlab-psql /opt/gitlab/embedded/bin/pg_restore -h /var/opt/gitlab/postgresql \
     -d registry --exit-on-error <file>_registry.dump
   gitlab-ctl start registry
   ```

   Without a dump, take the database from a copy of the old data disk, as on 2026-12-14 from `tank/migration/pve-20261212/gitlab0-scsi1.qcow2`. Attach it read-only with `qemu-nbd --read-only` and mount it with `-o ro,noload` by device path (it has the same `gitlab-data` label as the live disk). Copy its `postgresql/data` somewhere writable, `chown -R gitlab-psql:`, start it with the embedded `pg_ctl` on another port and a private socket directory, `pg_dump -Fc registry`, and restore that as above.
6. Check with `gitlab-rake gitlab:check SANITIZE=true` and `gitlab-rake gitlab:doctor:secrets`, then sign in and open a project, a pipeline's artifacts and a registry image.

Restore before 07:00 UTC, or the nightly backup of the empty instance lands in `gitlab-backups`.

`gitlab-backups` has a lifecycle rule, `expire-backups-after-14-days`, that deletes backups 14 days after upload and aborts multipart uploads left incomplete for a day. gitlab0 keeps two days of local copies. The rule lives in Garage, not in this repository, and only a bucket owner can change it, which the `gitlab0` key is not. To change it, create a temporary key with owner on `gitlab-backups`, send `PUT /gitlab-backups?lifecycle` with a `Content-MD5` header, then delete the key.
