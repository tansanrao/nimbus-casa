# Sandcrawler snapshots and Immich backups

HexOS manages local Photos restore points. Backrest runs on Sandcrawler and sends a separate, client-side encrypted copy of Immich to Backblaze B2. TrueNAS and Backrest hold these settings. Reapplying OpenTofu, Ansible or Flux won't recreate them.

**Recovery status, 2026-12-17:** The first upload started. Completion, repository integrity and a restore have yet to be verified. Keep the old TrueNAS Cloud Backup repository separate and intact until recovery succeeds and the owner approves retirement.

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

- [ ] Check the completed operation for errors and unreadable files. Browse the snapshot for originals, profiles and a recent database dump.
- [ ] Run a full repository check including stored data. Record the result separately from scheduled sample checks.
- [ ] Restore representative photos, videos and a dump into isolated staging storage. The app has no writable restore mount. Keep the production source read-only and compare restored checksums with the corresponding originals.
- [ ] Follow the [Immich restore procedure](https://docs.immich.app/administration/backup-and-restore/) for the backed-up version in an isolated instance. Recreate required directories and marker files, regenerate thumbnails and transcodes, and verify albums and playback.
- [ ] Confirm recovery without the installed Backrest configuration. Record the snapshot ID, date, versions and outcome without credentials or personal filenames.
- [ ] Configure alerts for failed backups, stale dumps and B2 spending. Confirm the repository check and prune schedules in Backrest.
