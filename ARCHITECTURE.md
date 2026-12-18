# Architecture

Nimbus Casa is a single-host homelab. Public traffic enters through a Hetzner VPS and reaches Kubernetes over a WireGuard tunnel to a home connector VM. Cloudflare only serves DNS.

Last updated: 2026-12-18

## Hosts

| Host | Address | Role | Managed by |
| --- | --- | --- | --- |
| HexOS on TrueNAS 25.10 (`sandcrawler`) | `10.10.40.10` | Bare-metal NAS, NFS exports and hypervisor for every VM below. TrueNAS's interface is on ports 81 and 444 | Manual; VMs by `opentofu/` |
| `k8s0` | `10.10.40.40` | Single-node Talos Kubernetes cluster | `talos/`, `kubernetes/` |
| `connector0` | `10.10.50.21` | WireGuard and HAProxy endpoint for the VPS | `opentofu/`, `ansible/` |
| `nexus-kb` | `10.10.40.23` | Ubuntu 26.04 host for the Nexus application | `opentofu/`, `ansible/` |
| `gitlab0` | `10.10.40.24` | GitLab EE (Omnibus) on Ubuntu 26.04: `code.twicecooked.software` and `registry.twicecooked.software` | `opentofu/`, `ansible/` |
| `runner0` | `10.10.40.25` | Single-node Talos cluster running gitlab-runner. Untrusted CI jobs | `talos-runner/` |
| `gw0.kiad.tansanrao.net` | Hetzner | Public edge: HAProxy, WireGuard, Gatus | `ansible/` |

There is one NAS host, which also runs every VM, so it is the largest single point of failure.

## Network

| VLAN | Subnet | Use |
| --- | --- | --- |
| MGMT | `10.10.1.0/24` | UniFi management |
| CORE | `10.10.10.0/24` | Trusted user devices, Apple TV and HomePods |
| GUEST | `10.10.20.0/24` | Guest devices in the Hotspot zone |
| IOT | `10.10.30.0/24` | Reserved for IoT devices |
| HOMELAB | `10.10.40.0/24` | The NAS and its management interface, application VMs and services |
| EDGE | `10.10.50.0/24` | VLAN 50 in UniFi's DMZ zone. Only `connector0`, with gateway and DNS `10.10.50.1` |

CORE retains unrestricted access to HOMELAB for SMB and local applications. The 2026-12-18 UniFi review did not verify GUEST isolation.

The cleanup removed both firewall exceptions to the retired Proxmox host (from CORE and `k8s0`) and the UniFi Mullvad network. Kubernetes still uses Mullvad through Gluetun. The IPv6 static route on CORE serves the Thread network.

HOMELAB allocation:

- `10.10.40.1`: UniFi gateway.
- `10.10.40.21`–`10.10.40.39`: static VM addresses. In use: `nexus-kb` `.23`, `gitlab0` `.24`, `runner0` `.25`.
- `10.10.40.41`–`10.10.40.99`: Kubernetes node, Cilium LoadBalancer and service addresses. In use: SMTP relay `10.10.40.55`, Envoy internal `10.10.40.61`, Envoy external `10.10.40.62`, Dragonfly `10.10.40.71` and the authentik LDAP outpost `10.10.40.72`.
- `10.10.40.100`–`10.10.40.250`: DHCP.

Only `connector0` uses `br2`. UniFi routes its traffic to HOMELAB. The VPS has a WireGuard route to the connector peer only. Both relays use Tailscale for administration.

UniFi blocks new connections between EDGE and HOMELAB except for the destinations and ports below. The services use TCP, but the UniFi policy table showed `Protocol: All` for all five exceptions on 2026-12-18. Allow return traffic for each rule.

| Source | Destination | Ports |
| --- | --- | --- |
| `connector0` | Envoy external `10.10.40.62` and NAS proxy `10.10.40.10` | 443 |
| `connector0` | GitLab `10.10.40.24` | 10022, 10080, 10443 |
| `connector0` | Envoy internal `10.10.40.61` | 19532 only, never 443 |
| `k8s0` | `connector0` | 9100, 8405, 9101, 9102 |

## Administration and relay isolation

The [Tailscale policy](tailscale/README.md) grants three administrator devices unrestricted access to managed infrastructure and each other. The encrypted policy keeps device identities out of plaintext documentation. Apply it in the Tailscale console. The retired operator and orb integrations no longer have enrollment trust. UniFi Teleport remains a separate recovery path.

Both relays accept administrative SSH over Tailscale. On `gw0`, the named administrator account retains both administrators' keys. Direct root SSH and OpenSSH forwarding are disabled. The Hetzner Cloud Firewall is manual; Ansible manages the host firewall, sandboxes HAProxy on both relays and runs Gatus on `gw0` as a non-root user with a read-only filesystem and resource limits. See the [firewall rules and rebuild order](ansible/README.md#gw0-firewalls).

The [EDGE bridge](opentofu/truenas/README.md#edge-bridge) uses the second Mellanox port on Sandcrawler, directly connected to the Cloud Gateway Fiber. The Pro Max 16 carries the separate HOMELAB connection. UniFi owns the port profile and inter-zone rules; TrueNAS owns the unnumbered bridge and IPv6 tunables. The migration moved the connector's only NIC to EDGE. Public services and metrics were checked after cutover and the disposable test VM was removed.

The relays route traffic without checking application entitlements. Gatehouse is a design only. It would require authorization before forwarding external requests while leaving local DNS and LAN access independent of the public relay.

## Ingress

```mermaid
flowchart LR
  client["Client"] --> dns["Cloudflare DNS (DNS only)"]
  dns --> vps["gw0 HAProxy :443"]
  vps -- "WireGuard 10.200.0.1 → 10.200.0.2, PROXY v2" --> conn["connector0 HAProxy"]
  conn -- "PROXY v2" --> ext["Envoy external 10.10.40.62"]
  lan["LAN client"] --> unifi["UniFi DNS"]
  unifi --> ext
  unifi --> int["Envoy internal 10.10.40.61"]
  ext --> apps["Kubernetes apps"]
  int --> apps
```

Public path:

1. external-dns publishes each `envoy-external` route as a CNAME to `external.nimbus.casa`. Cloudflare resolves `external.nimbus.casa` to `gw0.kiad.tansanrao.net`. Records are DNS-only.
2. VPS HAProxy redirects port 80 to HTTPS and passes TLS on port 443 through, unterminated, to `10.200.0.2:443` with PROXY protocol v2.
3. `connector0` accepts only the VPS WireGuard peer on port 443 and forwards to Envoy external with PROXY v2. `jellyfin.` and `photos.nimbus.casa` are the exception: connector0 passes them by SNI to Nginx Proxy Manager on the NAS (`10.10.40.10:443`), so they don't depend on k8s0. Their records in Cloudflare and UniFi are managed by hand, and NPM can't read a PROXY header, so those apps see connector0 as the client.
4. Envoy terminates TLS with cert-manager certificates and routes by hostname.

On the home network, UniFi resolves `external.nimbus.casa` directly to `10.10.40.62`. Envoy external accepts connections with or without a PROXY header so both paths work. LAN clients could spoof that header, so this listener should only be reachable from trusted networks and the connector. Routes on `envoy-internal` resolve only in UniFi DNS.

WireGuard peers allow only each other's `/32` (`10.200.0.1` and `10.200.0.2`). nftables on both hosts is the enforcement boundary; HAProxy only routes.

### GitLab

GitLab uses port 22 on its own Hetzner Floating IP. The [gw0 firewalls](ansible/README.md#gw0-firewalls) allow public GitLab SSH while restricting administrative SSH to Tailscale. Its public A records are managed by hand, outside external-dns.

1. nftables on gw0 rewrites `5.161.18.14` ports 22, 80 and 443 to 10022, 10080 and 10443. HAProxy forwards those as TCP with PROXY v2 to the same ports on `10.200.0.2`.
2. connector0 accepts them only from `10.200.0.1` on `wg0` and forwards them, still with the client's PROXY header, to the same ports on `10.10.40.24`.
3. On gitlab0, HAProxy owns every client-facing port. The 100xx ports accept PROXY only from connector0 (nftables). Ports 22, 80 and 443 take direct LAN, HOMELAB and runner0 connections, which cannot send a header. Both sets forward with PROXY v2 to Omnibus nginx (`127.0.0.1:80/443`) and `gitlab-sshd` (`127.0.0.1:2222`), which require it. GitLab therefore logs real client addresses on every path.
4. nginx terminates TLS with one Let's Encrypt certificate for both hostnames, issued over HTTP-01 through the same path. Admin OpenSSH on gitlab0 is on port 2022.

runner0 shares HOMELAB with GitLab. Cilium on runner0 limits CI job pods to cluster DNS, `10.10.40.24:443` and the public internet, and blocks every other private address, the node's own APIs included ([policy](talos-runner/gitlab-runner/networkpolicy.yaml)). The limit lives inside the VM, so a job that escapes its container to the node is not held by it; Proxmox's per-VM firewall used to cover that case, and a separate VLAN with UniFi rules would again. runner0 has no Flux and never holds the repository's age key; `task runner:deploy` installs gitlab-runner from a workstation.

Cloudflare Tunnel was removed from the cluster in April 2026. `nexus-kb` is the exception: a separate Cloudflare tunnel on that host forwards `app.nexus-kb.com` (see [ansible/README.md](ansible/README.md)).

## Kubernetes

Flux reconciles `kubernetes/` from this repository. Talos 1.14 runs Kubernetes 1.37 on `k8s0`, with Cilium for networking and policy and Envoy Gateway for ingress. Apps are split into namespaces with default-deny Cilium policies; see [docs/workload-isolation.md](docs/workload-isolation.md).

Storage:

- `openebs-lvm`: thin-provisioned LVM on the node's data disk, a zvol on the NAS's single-NVMe `fast-unsafe` pool. Application PVCs are backed up by VolSync with restic. See the [OpenEBS runbook](kubernetes/apps/openebs-system/openebs/README.md).
- `nfs-mediastore`: Sandcrawler exports `tank/mediastore` read/write to `k8s0` only, mapping all NFS requests to `ncasa`. Local ZFS snapshots stay on the same pool. The Immich B2 plan excludes this dataset.

Databases run in Kubernetes, managed by operators:

| CloudNativePG cluster | Databases |
| --- | --- |
| `authentik/auth` | authentik |
| `media-database/media` | Radarr, Sonarr, Sonarr Anime, Prowlarr |
| `database/postgres` | Mealie, Miniflux |
| `database/paradedb` | Links (with `pg_search` and `vector`); an empty `app` database for upcoming apps |

All clusters run PostgreSQL 18 with one instance. The Barman Cloud plugin archives WAL continuously and takes a base backup daily at 07:00 UTC to `s3://crunchy-pgo/cnpg/<cluster>-v2/` on Garage, kept for 14 days. Each cluster bootstraps by restoring from `s3://crunchy-pgo/cnpg/<cluster>/`, the archive the Proxmox-era k8s0 wrote, so a rebuilt k8s0 keeps its data; the next rebuild should bump the suffix again. Off-site copies come from replicating Garage as a whole, which is not set up yet. `scripts/check-postgres.py --live` checks cluster health, WAL archiving and backup age.

Dragonfly in `database` provides the Redis-compatible cache.

Jellyfin and Immich run on the NAS as HexOS apps with the Arc GPU and local accounts, so they keep working while k8s0 is down. Jellyfin keeps writable media mounts to save artwork and metadata alongside the files. Seerr and Jellystat have their own storage and no direct media mounts.

The TrueNAS catalog runs Jellystat and Nginx Proxy Manager as root inside their containers. Neither mounts the NAS pools directly. Keep proxy administration separate from the HTTPS listener used by `connector0`. HexOS manages the pools and Docker itself, so treat Deck access as NAS administration. Tailscale uses host networking for infrastructure access.

Garage publishes only its S3 and administration APIs on the HOMELAB address. RPC and static website hosting stay on the container network. See [Garage bindings and verification](docs/sandcrawler-storage.md#garage-service-bindings) and [VolSync recovery](docs/sandcrawler-storage.md#volsync-recovery).

SMB guests can read `mediastore` and `vm-install-media` only. `tansanrao` can write to both, has private read/write access to `backup` and `tansanrao`, and can only read `Photos` over SMB. Immich writes directly to its child dataset. The [Sandcrawler storage runbook](docs/sandcrawler-storage.md) covers the TrueNAS ACLs that enforce these permissions and how to verify them after HexOS changes.

HexOS manages local Photos restore points. The [Immich backup runbook](docs/immich-backups.md) covers dataset permissions, rollback, encrypted B2 backups through Backrest and recovery checks.

HexOS and TrueNAS manage MFA separately. Sandcrawler has global TrueNAS 2FA enabled with a window of `0`. Direct web logins as `truenas_admin` require a password and a TOTP code. After a rebuild, enroll the account as well as enabling global 2FA. SSH remains disabled.

HexOS and repository automation use separate TrueNAS API keys. Both grant full administrator access without a TOTP challenge. On December 18, 2026, we verified a fresh TrueNAS login with TOTP, HexOS Deck access and a new API connection from the repo.

## Configuration layers

- Flux (`kubernetes/`) owns everything in the cluster.
- OpenTofu (`opentofu/truenas/`) creates the VMs on the NAS through the TrueNAS API: `connector0`, `nexus-kb` and `gitlab0` from the Ubuntu 26.04 cloud image with cloud-init, and `k8s0` and `runner0` from Talos Image Factory images, booted into maintenance mode for talhelper. The VPS was created by hand.
- Ansible (`ansible/`) configures the VPS, `connector0`, `nexus-kb` and `gitlab0`.
- talhelper (`talos-runner/`) configures `runner0`; its helmfile deploys gitlab-runner.

Every host and the cluster run in UTC, and schedules are written in UTC. Backrest runs at 03:00 UTC after Immich's database dump. The usual maintenance window is 07:00 to 09:00 UTC, which is 02:00 to 04:00 EST or 03:00 to 05:00 EDT. Other backups start at 07:00, Ubuntu hosts install upgrades from 07:00 and reboot at 08:30 when an upgrade needs it, and Recyclarr syncs at 08:00. TrueNAS scrubs its pools from Sunday 07:00 when the last scrub is over 35 days old; that schedule lives in TrueNAS, not here. Kubernetes CronJobs use the cluster's UTC clock even when the pod sets `TZ`.

Secrets are SOPS-encrypted with age: `*.sops.yaml` in `kubernetes/` and `talos/`, `group_vars/*.sops.yml` in `ansible/`. Kubernetes apps also read secrets from 1Password through External Secrets. Keep secrets out of OpenTofu state.

## Alerting

Prometheus, Alertmanager and Grafana run in `observability` and are served on `envoy-internal` at `prometheus.tansanrao.net`, `alertmanager.tansanrao.net` and `grafana.tansanrao.net`, with a `*.tansanrao.net` certificate on a listener of its own. UniFi DNS is the only resolver for these names; Cloudflare has no record. Fluent Bit ships every container's logs to VictoriaLogs in the same namespace, which keeps 7 days or 50 GiB and serves `logs.tansanrao.net`.

Prometheus also scrapes the hosts outside Kubernetes, from k8s0's node address `10.10.40.40`: node_exporter on TrueNAS (`sandcrawler`), `connector0`, `nexus-kb`, `gitlab0` and `gw0`; smartctl_exporter on TrueNAS; HAProxy on `connector0` and `gw0`; and Garage. `gw0`'s exporters are reached through TCP relays on `connector0` (ports 9101 and 9102) over WireGuard. Each host's `instance` label is its hostname.

`connector0` sends its journal and `gw0`'s uploads to the dedicated upload-only listener at `journal.tansanrao.net:19532` over TLS. `gw0` reaches the relay over WireGuard. The old HOMELAB allowance was removed. The journal uploader backlog remains unresolved; healthy metrics do not confirm log delivery. `nexus-kb` and `gitlab0` upload directly to `logs.tansanrao.net:443`. TrueNAS runs its exporters and Fluent Bit as a custom app (`truenas/monitoring/`).

Alertmanager in `observability` sends warnings to Pushover at normal priority every 12 h and critical alerts at high priority every 4 h. Its always-firing `Watchdog` alert is a heartbeat: every 5 minutes it posts to Gatus on `gw0` at `https://gw0.kiad.tansanrao.net/api/v1/endpoints/monitoring_alertmanager/external` with a bearer token, over the internet rather than the tunnel. Gatus pages through Pushover when no heartbeat arrives for 15 minutes, which covers Alertmanager, Prometheus, the cluster, the home connection and the NAS being down.

On `gw0`, HAProxy terminates TLS only for `gw0.kiad.tansanrao.net` and `status.tansanrao.net`, with one Let's Encrypt certificate for both. It passes `POST` requests for Gatus's external endpoint API, and `GET` and `HEAD` requests for `status.tansanrao.net` to Gatus's read-only UI, except `/metrics`; everything else gets 403. certbot validates with the HTTP-01 challenge: HAProxy sends `/.well-known/acme-challenge/` for those hostnames on port 80 to certbot's standalone server on `127.0.0.1:8402`, so no DNS API credentials are involved. Gatus listens on `127.0.0.1` only. Other applications follow the [ingress routes](#ingress).

## Not built yet

- L7 TLS termination on the VPS for services on separate VMs. The HAProxy map `vm-services.map` exists but is unused.
- External checks from the VPS. Gatus on `gw0` only watches Alertmanager's heartbeat; in-cluster Gatus covers internal checks.
- Off-site replication of Garage.

## Risks

- One host for the NAS and every VM, and one Kubernetes node.
- PostgreSQL data lives on single-node `openebs-lvm` volumes. Recovery depends on the Garage backups, so test restores and replicate Garage off-site.
- The VPS is internet-facing and holds a WireGuard key for the EDGE connector. Keep its firewall tight, its packages patched and its services minimal.
- TLS passthrough keeps certificates in one place but gives the VPS no HTTP-level visibility. Its logs carry client IPs, not hostnames or paths.
