# Sandcrawler snapshots and Immich backups

HexOS manages local Photos restore points. Backrest runs on Sandcrawler and sends a separate, client-side encrypted copy of Immich to Backblaze B2. TrueNAS and Backrest hold these settings. Reapplying OpenTofu, Ansible or Flux won't recreate them.

**Recovery status, 2026-12-18:** Both initial B2 backups succeeded. An isolated PostgreSQL restore passed. A full repository check, independent media comparison and end-to-end Immich restore remain open. Keep the old TrueNAS Cloud Backup repository separate and intact until recovery succeeds and the owner approves retirement.

## Photos permissions and rollback

The [HexOS Immich installer](https://github.com/eshtek/hexos-app-catalog/blob/15cba2f926f8d7c45b455688e24bb4dad7ffb640/immich.json) uses the Photos location. Keep the share enabled, private and read-only for `tansanrao`, with guest access off and access-based enumeration on. Immich mounts `/mnt/tank/Photos/immich` as `/data`. HexOS Repair Access skips nested datasets and does not set share privacy.

On December 18, the child's legacy POSIX ACL type blocked TrueNAS from updating the SMB share under its NFSv4 parent. With SMB isolated and writers stopped, we converted only the child to NFSv4/Passthrough. Its inheritable ACL grants the owner full control and UID `568` Modify. We removed the old UID `1001` grant. Do not propagate the parent's broader filesystem permissions into the library.

Before and after conversion, all 241,239 files and 135,206 directories belonged to `568:568`. The isolated rehearsal confirmed that UID `568` could write and UIDs `1001` and `65534` could not. After restart, the owner confirmed private access in HexOS Deck and successful Immich uploads. Backrest retained its read-only mount.

TrueNAS holds `@pre-acl-20261218-1817` on `tank/Photos`, `tank/Photos/immich` and `ssd-rz1/Apps/immich/postgres_data`. Cleanup removed four temporary clones, three empty parents and the rehearsal-only snapshot. All 62 production snapshots and their holds remained intact. Get separate approval before releasing the holds.

**ZFS rollback alone does not restore the ACL type.** To recover the old permissions, isolate SMB, stop writers and preserve newer media and database changes together. Rehearse the swap again using a fresh clone of the held child snapshot under a protected NFSv4/Passthrough parent. Set `acltype=posix`, `exec=off` and `setuid=off` at clone creation. Verify permissions and reconcile newer uploads with the database before switching paths. Keep the current datasets intact.

## Local restore points

`tank/Photos/immich` is a child dataset of `tank/Photos`. A snapshot of the parent alone misses the library. On December 17 both a manual and an automatic HexOS restore point produced snapshots on both datasets, with matching ZFS transaction groups within each pair. HexOS owns the schedule. There was no separate TrueNAS periodic snapshot task.

The retention target is 48 hourly, 30 daily, 8 weekly and 3 monthly restore points. Confirm the saved tiers and expiry in HexOS. Local snapshots share the pool's failure domain.

## Backrest on TrueNAS

| Setting | Installed configuration |
| --- | --- |
| TrueNAS community app | Backrest 1.15.1, package 1.1.24 at installation |
| Runtime | UID/GID `568:568`, 2 CPUs, 4 GiB RAM, host networking off |
| Management | HTTP on `10.10.40.10:30329` only, reachable via the private route over Tailscale. HTTPS is deferred. Keep this off public ingress. |
| State | `config`, `data` and `cache` under `/mnt/ssd-rz1/Apps/backrest`, mode `0700` |
| Source | `/mnt/tank/Photos/immich` mounted read-only at `/sources/immich` |

The Apps SMB share is disabled, not deleted. No SMB or NFS export covered Backrest state at installation. Keep it private: Backrest's configuration contains credentials. Keep the repository password and B2 recovery access available independently of the NAS. Never commit config exports, keys or passwords.

## What the off-site copy covers

The `sandcrawler-immich` plan backs up `/sources/immich` to `b2-immich`. It includes `library`, `upload`, `profile` and `backups`. The only exclusions under that source are `thumbs`, `encoded-video` and `.zfs`. The plan does not cover `mediastore`, other NAS datasets, TrueNAS configuration exports or Kubernetes databases.

Immich writes compressed PostgreSQL dumps into `backups`. The latest dump observed on December 17 finished around 02:02 UTC. Backrest runs daily at **03:00 UTC** with no upload limit. It copies existing dumps and does not trigger a new one. A successful file backup can still contain a stale database. Never substitute a live copy of `/mnt/ssd-rz1/Apps/immich/postgres_data` for a dump.

| Setting | Value |
| --- | --- |
| Backend | Restic over the B2 S3 API, `s3.us-west-002.backblazeb2.com` |
| Bucket | `nimbus-casa-immich`, separate from the legacy repository |
| Snapshot retention | 3 latest, 14 daily, 8 weekly, 12 monthly and 3 yearly |
| Initial source estimate | 252.35 GiB before compression and deduplication |
| Budget | Under $10/month for the new backups alone. At $6.95 per decimal TB, 252.35 GiB stored for 30 days costs about $1.88. Track actual B2 storage including retained versions. |

## Verify recovery before retiring the old copy

- [x] Confirm both pre-cutover backups succeeded (`85b4d341` and `ef1bb624`).
- [x] Restore the December 18 Immich 3.4.3 dump from `ef1bb624`. Restic verification, SHA-256 comparison with the original and gzip validation passed. An isolated PostgreSQL 18 import recovered 64,910 assets and 74 albums with no missing owners.
- [x] Verify matching automatic HexOS restore points after conversion. Both `tank/Photos` and `tank/Photos/immich` have `@hexos-auto-20261218-1900` in ZFS transaction group `9457931`.
- [ ] Check the first post-cutover backup (December 19, 03:00 UTC) for unreadable files, originals, profiles and a fresh dump.
- [ ] Run a full repository check including stored data. Record the result separately from scheduled sample checks.
- [ ] Compare restored photos and videos with the originals by checksum on the NAS. The owner restored a sample but skipped independent comparison. Keep the production source read-only. The dump and media staging copies remain under Backrest's private cache, separate from the deleted ACL clones.
- [ ] Follow the [Immich restore procedure](https://docs.immich.app/administration/backup-and-restore/) for the backed-up version in an isolated instance. Recreate required directories and marker files, regenerate thumbnails and transcodes, and verify albums and playback.
- [ ] Confirm recovery without the installed Backrest configuration. Record the snapshot ID, date, versions and outcome without credentials or personal filenames.
- [ ] Configure alerts for failed backups, stale dumps and B2 spending. Confirm the repository check and prune schedules in Backrest.
