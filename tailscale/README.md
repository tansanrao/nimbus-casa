# Tailscale policy

`policy.sops.hujson` is the baseline saved manually in the [Tailscale console](https://login.tailscale.com/admin/acls). Git does not deploy it. `rollback.sops.hujson` preserves the original unrestricted policy from before the migration. Restoring it reopens access across the tailnet. Prefer the last working restricted policy for recovery.

## Enrollment cleanup

The tailnet owner confirmed revocation of the retired integration trust credentials. Keep credential values out of this repository, including the rollback copy.

- [ ] Remove the unused Apple TV enrollment from the [Machines console](https://login.tailscale.com/admin/machines). The policy grants it no access. Its alias remains only for denial tests.

## Updating the policy

SOPS encrypts each file as a single document to keep device names private and preserve HuJSON comments. From the repository root on Falcon, with the project's mise environment active:

```sh
sops decrypt tailscale/policy.sops.hujson | pbcopy
```

1. Before editing, confirm independent access through Teleport and compare the console policy with the last saved baseline. Reconcile any differences and retain an encrypted copy of the working policy for rollback.
2. Confirm the three administrator devices still own the listed addresses. Update the policy before retiring or reassigning an administrator address.
3. Replace the entire JSON editor contents. Appending grants would leave the old allow-all rule in force. Review Tailscale's validation and test results before approving any save. Clear the clipboard with `pbcopy < /dev/null`.
4. After an approved save, check administration, Rex, incoming shares and each exit node. If recovery is necessary, repeat the full replacement with the previous working policy.

Use `sops edit tailscale/policy.sops.hujson` for subsequent proposals. Keep plaintext exports out of Git.
