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

The storage review also found failed VolSync jobs for Kapowarr and Kavita before the media cutover. Check their latest successful backups separately. Deployment readiness does not verify backup health.

## Recovery points

Each of the four changed datasets has a held `@pre-storage-acl-20261218` snapshot. Cleanup removed the test app, four rehearsal clones, their staging parent and the rehearsal snapshots. All 39 production snapshots on these datasets and their holds remained intact. Get separate approval before releasing the four recovery holds.

Before recovery, isolate the affected shares, pause writers and preserve newer changes. A snapshot rollback alone does not restore the dataset ACL type or SMB configuration. Create an unshared clone with the original ACL type and mode listed above, verify access and ownership, and reconcile newer writes before switching paths. Keep the current datasets intact. Restore SMB permissions separately and repeat the client checks.
