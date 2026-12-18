# Sandcrawler storage access

TrueNAS manages the SMB share permissions and filesystem ACLs on Sandcrawler. OpenTofu, Ansible and Flux don't recreate them. All five active shares use datasets with NFSv4 ACLs and `aclmode=passthrough`.

| Share under `tank` | SMB guest | SMB as `tansanrao` | Other access |
| --- | --- | --- | --- |
| `backup` | Denied | Change | Historical Time Machine data. Time Machine sharing is off. |
| `tansanrao` | Denied | Change | Personal files. SSH is disabled. |
| `vm-install-media` | Read | Change | `libvirt-qemu` (UID 986) can modify installation media. |
| `mediastore` | Read | Change | Kubernetes via NFS (UID 1001) and Jellyfin via host mounts (UID 568) can modify media. |
| `Photos` | Denied | Read | Immich writes to `tank/Photos/immich`. Backrest mounts that child read-only. See [Immich backups](immich-backups.md). |

`Change` permits creating, editing and deleting files. The `Apps`, `Virtualization Install Media` and `vmdisks` SMB shares remain disabled. `Virtualization Install Media` is distinct from the active `vm-install-media` share. Treat installation images and cloud-init ISOs on the latter as guest-readable. Keep secrets out of them.

## Preserve guest read-only access

[HexOS Public folders](https://docs.hexos.com/features/folders) normally allow guest writes. On the two guest shares, keep the SMB share writable, grant `Everyone` Read and grant `tansanrao` Change. Setting the entire share read-only would also block authenticated writes. The underlying inheritable ACL grants `everyone@` Read, UID 0 Full Control and the named writers Modify. The two private writable datasets grant the owner Full Control and UID 3000 (`tansanrao`) Modify.

After changing privacy in Deck, check both the SMB share ACL and filesystem ACL. [Repair Access](https://docs.hexos.com/features/folders/repair-access) can replace custom filesystem permissions throughout a dataset. It skips nested datasets. Don't run it on these folders without a recovery snapshot and a plan to recheck each writer.

`ncasa` is a service account with UID/GID `1001:1001`, a `nologin` shell and SMB authentication disabled. The only NFS export is `/mnt/tank/mediastore`, restricted to `10.10.40.40/32` (`k8s0`) with Mapall user and group `ncasa`. The [media volume](../kubernetes/apps/media/shared/app/pvc.yaml) requests NFS 4.2. The server also supports NFSv3. SMB permissions do not control these mounts.

## December 18, 2026 cutover

We rehearsed all four changes on isolated clones. `backup` and `tansanrao` moved from POSIX/Discard to NFSv4/Passthrough. `mediastore` moved from POSIX/Passthrough. `vm-install-media` already used NFSv4/Passthrough and needed only permission changes. We disabled each affected SMB share during ACL type changes. For `mediastore`, we also paused Jellyfin, the NFS export and seven Kubernetes deployments: Kapowarr, Kavita, qBittorrent, Radarr, SABnzbd, Sonarr and Sonarr Anime.

NAS-local inventories matched before and after by entry type, UID and GID: 7,112 entries in `backup`, 23,357 in `tansanrao`, 11 in `vm-install-media` and 6,691 in `mediastore`. These were metadata checks, not content checksums.

- [x] On clones, confirm the intended writers can create, rename, hardlink and remove test files. Confirm that guests and `ncasa` cannot open either private folder.
- [x] From Falcon, mount both guest shares over SMB, list entries and confirm directory creation fails. Confirm both private shares refuse guest mounts.
- [x] From Sonarr as UID 1001, create, rename, hardlink, read and remove a temporary file over NFS. Verify all seven deployments are ready, all NAS apps are running and all five VMs remain running.
- [ ] Reconnect as `tansanrao` over SMB and create, rename and delete a temporary file on each writable share. The clone tests and live share ACL checks did not exercise an authenticated SMB session.

## VolSync recovery

The Kapowarr and Kavita failures predated the media cutover. On December 15 at 14:01 UTC, two Restic locks remained after their mover pods disappeared. The cause of the interruption is unknown. Retries saved snapshots but failed during `forget`, so VolSync reported failed runs and the repositories accumulated redundant snapshots.

On December 18, we confirmed that neither lock holder remained and no restore was running. A one-time `spec.restic.unlock` request on each affected ReplicationSource cleared one lock per repository. Both backups completed at 21:03 UTC. Each retention pass kept 29 snapshots and removed 1,797 snapshot references. This does not measure reclaimed storage or verify a restore.

If this recurs, check for active writers, restores and maintenance before requesting an unlock. Use a fresh token only on the affected source. Confirm `status.restic.lastUnlocked` matches the token, the mover succeeded and `lastSyncTime` advanced. Remove the request and verify the hourly schedule. Never unlock automatically on every run. See the [OpenEBS and VolSync runbook](../kubernetes/apps/openebs-system/openebs/README.md) for restore procedures.

## Garage service bindings

Garage runs as UID 568 on a single node. TrueNAS stores these settings in Apps → Garage → Edit → Network. Only the two published ports should appear in the host port mappings.

| Service | TrueNAS bind mode | Purpose |
| --- | --- | --- |
| S3 API | Publish `10.10.40.10:30188` | Object storage behind `https://s3.kbcb.tansanrao.net` for VolSync, CloudNativePG and GitLab |
| Administration | Publish `10.10.40.10:30190` | Administration and Prometheus `/metrics` from `k8s0` |
| RPC | Expose `30187` on the container network only | Revisit before adding a Garage peer |
| S3 Web | Expose `30189` on the container network only | No static website consumers |

Binding to the NAS address does not restrict source IPs. Keep the administration API off public ingress. Any future access restriction must preserve the Prometheus scrape and the administrative path. Traffic from `k8s0` to Sandcrawler stays on HOMELAB and does not cross the UniFi gateway.

On December 18 at 21:44 UTC we changed only the network settings. TrueNAS reported the two expected host bindings. Garage reported one connected, healthy storage node and Prometheus scraped it successfully. GitLab confirmed that an existing remote artifact was present. All 11 VolSync sources completed fresh backups by 21:46:38 UTC. We removed the manual triggers and verified the hourly schedules.

`python3 scripts/check-postgres.py --live` confirmed healthy archiving and recent base backups on all four clusters. No WAL segments were waiting. Three clusters archived new segments after the change. ParadeDB had no new archive at verification time. Off-site Garage replication remains outstanding.

## SMB dataset recovery points

TrueNAS holds `@pre-storage-acl-20261218` on `backup`, `tansanrao`, `vm-install-media` and `mediastore`. Cleanup removed the test app, four rehearsal clones, their staging parent and the rehearsal snapshots. All 39 production snapshots on these datasets and their holds remained intact. Get separate approval before releasing the four recovery holds.

Before recovery, isolate the affected shares, pause writers and preserve newer changes. A snapshot rollback alone does not restore the dataset ACL type or SMB configuration. Create an unshared clone with the original ACL type and mode listed above, verify access and ownership, and reconcile newer writes before switching paths. Keep the current datasets intact. Restore SMB permissions separately and repeat the client checks.
