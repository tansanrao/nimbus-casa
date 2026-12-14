# OpenEBS LVM and VolSync

Talos exposes the node's second NVMe as a raw volume at `/dev/disk/by-partlabel/r-openebs-lvm`. It holds the `openebs-vg` volume group and its thin pool. The Talos config loads `dm_snapshot` and `dm_thin_pool` so OpenEBS can take thin snapshots.

- StorageClass `openebs-lvm`: thin-provisioned. All application and database PVCs use it.
- StorageClass `openebs-lvm-shared`: the same, but several pods on the node can mount one volume. Links' artifact volume uses it, because its API and capture worker both mount it.
- VolumeSnapshotClass `openebs-lvm-snap`: used by VolSync.
- `openebs-hostpath`: VolSync cache PVCs, which need no snapshots.

## Backups

| Data | Backed up by |
| --- | --- |
| App PVCs: `links/links`, `mealie/mealie`, `papers/papers`, `media-services/kavita`, `media/{kapowarr,qbittorrent,radarr,recyclarr,sabnzbd,sonarr,sonarr-anime}` | VolSync restic, hourly from a snapshot. Keeps 24 hourly and 7 daily. |
| CloudNativePG volumes (`<cluster>-1`, label `cnpg.io/cluster`) | Barman Cloud to Garage. See [ARCHITECTURE.md](../../../../ARCHITECTURE.md#kubernetes). |
| NFS PVCs (`nfs-mediastore`) | The NAS |
| `observability/*` (Prometheus, Alertmanager, Grafana, VictoriaLogs) | Nothing. Metrics, logs, silences and UI-edited Grafana settings are lost on a rebuild. |

`media/kavita` is the pre-isolation copy, kept with its suspended legacy Kustomization. Its VolSync source stopped on 2026-10-31.

k8s0 is rebuilt from Git and S3 alone. Each app PVC from `kubernetes/components/volsync` names its `<app>-dst` ReplicationDestination as `dataSourceRef`, so on a new cluster the PVC stays Pending until VolSync restores the latest restic snapshot into it, and the app can't start on an empty volume. On a running cluster the populator only acts when the PVC is created, so nothing overwrites live data.

`scripts/audit-volsync-openebs.sh` lists protected, excluded and unprotected PVCs, sync status, thin pool free space and Released PVs. Prometheus alerts when the VolSync metrics endpoint disappears, a volume is out of sync, or a source has never completed. Nothing alerts on thin pool usage; check `LVMNode` capacity and extend the pool before it fills.

## Restoring a PVC

A restore replaces the PVC with a new one made from the latest backup.

1. Check that the latest backup succeeded: `kubectl get replicationsources -A`.
2. Suspend the app's Flux Kustomization and stop every writer: scale the workload to zero or suspend its HelmRelease.
3. Restore into a new snapshot with a new token. VolSync only starts a restore when the token changes. Wait until `status.latestImage` names the new snapshot.

   ```sh
   kubectl -n <namespace> patch replicationdestination <app>-dst --type merge \
     -p '{"spec":{"trigger":{"manual":"restore-YYYYMMDDHHMMSS"}}}'
   kubectl -n <namespace> get replicationdestination <app>-dst -w
   ```

4. Delete the PVC, then resume the Kustomization. Flux recreates the PVC, and VolSync fills it from the new snapshot.
5. Start the workload and check the app.
6. Look for leftovers: `kubectl get pv | grep Released`, `kubectl get volumesnapshots -A` and `kubectl get lvmsnapshots.local.openebs.io -A`.

## Bootstrapping the volume group

This is only needed on a new node or disk.

1. Check that Talos created the raw volume and loaded the modules. If either module is missing, apply the Talos config and reboot.

   ```sh
   talosctl -n 10.10.40.40 get volumestatus r-openebs-lvm
   talosctl -n 10.10.40.40 read /proc/modules | grep -E 'dm_snapshot|dm_thin_pool'
   ```

2. Talos has no LVM tools, so create the volume group and thin pool from a debug pod. LVM only scans the container's `/dev`, so bind the host's `/dev` over it first. Create the thin pool yourself: otherwise OpenEBS sizes it to the first volume it provisions (15 GiB on the 2026-12-14 rebuild) and overcommits it with every later one. The pool leaves about 120 GiB of the 1 TiB disk free for growing it later.

   ```sh
   kubectl debug node/k8s0 -it --image=debian:12-slim --profile=sysadmin -- sh
   apt-get update && apt-get install -y lvm2 util-linux
   mount --rbind /host/dev /dev
   mkdir -p /run/udev && mount --rbind /host/run/udev /run/udev || true
   pvcreate /dev/disk/by-partlabel/r-openebs-lvm
   vgcreate openebs-vg /dev/disk/by-partlabel/r-openebs-lvm
   lvcreate -T openebs-vg/openebs-vg_thinpool -L 900g --poolmetadatasize 1g
   ```

3. Exit and delete the `node-debugger-k8s0-*` pod in `default`.
4. Check that `kubectl -n openebs-system get pods` is healthy and that `kubectl get sc openebs-lvm` lists the class.
