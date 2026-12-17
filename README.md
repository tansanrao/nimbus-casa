# Nimbus Casa

Infrastructure as code for the Nimbus Casa homelab: a single-node Talos Kubernetes cluster managed by Flux, plus the VMs and the Hetzner VPS around it. [ARCHITECTURE.md](ARCHITECTURE.md) describes the hosts, network, ingress path and databases.

## Layout

| Path | Contents |
| --- | --- |
| `kubernetes/` | Flux apps, shared components and cluster settings |
| `talos/` | talhelper configuration and patches for `k8s0` |
| `talos-runner/` | talhelper configuration for `runner0` and its gitlab-runner helmfile |
| `bootstrap/` | One-time cluster bootstrap resources |
| `opentofu/truenas/` | VMs created on the NAS (`connector0`, `nexus-kb`, `gitlab0`) |
| `ansible/` | Configuration for the VPS, `connector0`, `nexus-kb` and `gitlab0` |
| `scripts/` | Static checks and live verification scripts |
| `docs/` | Runbooks and isolation notes |
| `.taskfiles/` | Taskfile modules for `bootstrap:` and `talos:` |

## Setup

Tools are pinned in `.mise.toml`:

```sh
mise trust
mise install
```

SOPS decrypts secrets with the age key at `age.key`, which is gitignored. A copy is kept in 1Password; without it, no encrypted secret here can be decrypted, including the Talos secrets, so restore it from there before rebuilding anything. The Taskfile sets `KUBECONFIG`, `SOPS_AGE_KEY_FILE` and `TALOSCONFIG` from the repository root.

## Common tasks

```sh
task reconcile                 # Flux pulls the latest commit
task talos:generate-config
task talos:apply-node IP=? MODE=?
task talos:upgrade-node IP=?
task talos:upgrade-k8s
task opentofu:plan             # also: fmt, validate, apply
task ansible:check             # also: inventory, syntax, apply
```

Talos upgrades drain the node by default. For planned downtime on the single-node
cluster, use `task talos:upgrade-node IP=10.10.40.40 DRAIN=false`. This skips
eviction, which the single-instance PostgreSQL disruption budgets block, and
reboots with the configured kubelet graceful shutdown period. Applications and
the Kubernetes API will be unavailable during the reboot. Verify backups first
and ensure the node is uncordoned; skipping drain does not undo a previous cordon.
Afterward, verify the Talos version, node readiness, application readiness, and
database WAL archiving. Preview the command without upgrading with
`task --dry talos:upgrade-node IP=10.10.40.40 DRAIN=false`.

Checks that need no cluster access:

```sh
python3 scripts/check-workload-isolation.py
python3 scripts/check-postgres.py
```

Run `scripts/check-postgres.py --live` and the `scripts/verify-*.py` scripts against the live cluster.

## Docs

- [Administration and relay isolation](ARCHITECTURE.md#administration-and-relay-isolation)
- [Tailscale policy and recovery](tailscale/README.md)
- [Sandcrawler snapshots and Immich backups](docs/immich-backups.md)
- [Workload isolation](docs/workload-isolation.md)
- [OpenEBS LVM and VolSync](kubernetes/apps/openebs-system/openebs/README.md)
- [VMs on the NAS](opentofu/truenas/README.md)
- [Ansible hosts](ansible/README.md)
