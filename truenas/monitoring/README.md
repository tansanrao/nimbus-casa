# TrueNAS monitoring app

One TrueNAS custom app with three containers:

| Container | Port | What it gives |
| --- | --- | --- |
| `node-exporter` | 9100 | Free space per dataset, ZFS pool state (`node_zfs_zpool_state`), ARC, disk I/O, NIC errors, NFS server stats |
| `smartctl-exporter` | 9633 | SMART health, temperatures, reallocated and pending sectors, NVMe wear and media errors |
| `fluent-bit` | none | The host journal and `middlewared.log`, sent to VictoriaLogs at `logs.tansanrao.net` |

Prometheus in k8s0 scrapes both exporters, and Garage's `/metrics` on port 30190, as `instance="sandcrawler"`, TrueNAS's hostname (`kubernetes/apps/observability/kube-prometheus-stack/app/scrapeconfig.yaml`). Their alerts are in `prometheusrule.yaml` next to it.

## Isolation

Both exporters listen on the NAS server address `10.10.40.10`. Node Exporter uses the host network, so its command sets the address. Docker publishes SMART's port on that address. These bindings don't restrict clients to `k8s0`. If the NAS address changes, update both bindings and the Prometheus targets together.

Node Exporter and Fluent Bit use read-only container filesystems, drop all Linux capabilities and set `no-new-privileges`. Node Exporter still needs the host PID and network namespaces and a read-only host filesystem mount for host metrics. Fluent Bit writes its cursors and queued logs to `/buffer`. Keep that mount writable across upgrades. SMART runs separately as privileged root for disk discovery and hardware access. The read-only `/dev` mount does not remove those privileges.

## Install

1. Check that the journal is persistent: `ls /var/log/journal` in the TrueNAS shell should list a machine-ID directory. If it does not, change `path` in `fluent-bit.yaml` to `/run/log/journal` and mount `/run/log/journal` instead of `/var/log`.
2. Check that TrueNAS resolves the log endpoint through UniFi: `getent hosts logs.tansanrao.net` should print `10.10.40.61`.
3. Check that `hostname` prints `sandcrawler`. That name is the `instance` label in `scrapeconfig.yaml` and the `_HOSTNAME` that `fluent-bit.yaml`'s `modify` filter adds to `middlewared.log`, so metrics and logs share one name. If the hostname changes, change both.
4. Create a dataset for the app, such as `<pool>/apps/fluent-bit`, with a `buffer` directory inside it, and copy `fluent-bit.yaml` into it.
5. Get the ingest password:

   ```sh
   SOPS_AGE_KEY_FILE=$PWD/age.key sops -d kubernetes/apps/observability/victoria-logs/app/ingest-users.sops.yaml | yq '.stringData["truenas-password"]'
   ```

6. In Apps → Discover → Install via YAML, paste `compose.yaml` with the correct dataset paths and `VL_PASSWORD` filled in, and name the app `monitoring`. Keep the populated YAML out of Git.

## Check

- `curl -s http://10.10.40.10:9100/metrics | grep node_zfs_zpool_state` lists every pool.
- `curl -s http://10.10.40.10:9633/metrics | grep smartctl_device_smart_status` lists every disk.
- In Grafana → Explore → VictoriaLogs, check `_HOSTNAME:sandcrawler _TRANSPORT:*` for fresh journal records. For `middlewared.log`, compare the file's latest write with `_HOSTNAME:sandcrawler NOT _TRANSPORT:*`. The tail input can stay quiet between writes. Check Fluent Bit's startup logs for both inputs and watch for permission errors and failed deliveries.
- In Prometheus → Status → Targets, the `node-exporter`, `smartctl` and `garage` targets for `sandcrawler` are up.

On December 18, 2026, before and after hardening, Prometheus reported 18 SMART health results, five online pools including boot, four data pool capacity readings and 41 successful Node Exporter collectors. The same 22 restricted ZFS mounts reported permission errors in aggregate. Keep dataset ACLs intact. The pool capacity alert uses only the four data pool roots.

## TrueNAS's own alerts

Pool degraded, SMART failures, scrub errors and pools over 80% are also TrueNAS alerts. Send them to Pushover directly, so they reach you while k8s0 is down: System → Alert Settings → Add, type Pushover, with your user key and a Pushover application token. Then send a test alert.

## Updating

Renovate updates the repo, but TrueNAS runs its own saved copy. Record the running image tags before editing the app, preserve the ingest credential and buffer path, then compare fresh scrapes and log delivery with the pre-update baseline. If coverage drops, restore the previous settings and image tags in TrueNAS and repeat the checks.
