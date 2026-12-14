# VMs on the NAS

OpenTofu creates the Ubuntu VMs on Sandcrawler, the HexOS (TrueNAS 25.10) server, with the official [`truenas/truenas`](https://registry.terraform.io/providers/truenas/truenas/latest) provider. Ansible configures them afterwards (see [ansible/README.md](../../ansible/README.md)).

| VM | TrueNAS name | Address | Size |
| --- | --- | --- | --- |
| `connector0` | `connector0` | `10.10.40.21/24` | 2 vCPU, 2 GiB RAM, 20 GiB disk |
| `nexus-kb` | `nexus_kb` | `10.10.40.23/24` | 8 vCPU, 16 GiB RAM, 400 GiB disk |
| `gitlab0` | `gitlab0` | `10.10.40.24/24` | 12 vCPU, 24 GiB RAM, 40 GiB OS + 300 GiB data disk |
| `sshtest0` | `sshtest0` | `10.10.40.29/24` | 1 vCPU, 2 GiB RAM, 10 GiB disk, only in the `test` workspace |

All run Ubuntu 26.04 from the cloud image. TrueNAS VM names allow only letters, digits and `_`, so `nexus-kb` is `nexus_kb` there.

## Where the files go

The VMs use HexOS's own **Virtualization** locations (**Settings** > **Locations**), the same places HexOS puts the VMs it creates. HexOS creates those datasets; OpenTofu only looks them up and fails if one is missing.

| What | Where | Variable |
| --- | --- | --- |
| VM disks, named like HexOS's: `<vm>-disk0`, `<vm>-disk1` | Virtual Disks, `SSDs/vmdisks` | `virtual_disks_dataset` |
| The cloud image and each VM's `<vm>-cloud-init.iso` | Install Media, `tank/vm-install-media` | `install_media_dataset` |

`SSDs` is the three-SN580 RAIDZ1 pool; HexOS names its pools itself. Production VMs belong on it, not on `fast-unsafe`, a single drive. If you move a location in HexOS, change the variable to match. HexOS lists ISOs directly in Install Media, so the seed ISOs show up in its disc lists and on each VM's **Disks** tab; the `.qcow2` image does not.

## How a VM is built

The provider manages zvols, VMs, their devices and power. It cannot upload files or write an image onto a zvol, so [`scripts/truenas-vm-media.py`](scripts/truenas-vm-media.py) does those steps from `terraform_data` provisioners, over the same API:

1. Download the cloud image, check it against Ubuntu's `SHA256SUMS`, and upload it once to Install Media.
2. Create the VM's zvols in Virtual Disks, thin-provisioned, and write the image onto the root zvol with `vm.device.convert`. The script refuses a zvol that a VM uses or that already holds data; pass `--force` to it by hand to overwrite one.
3. Build a NoCloud seed ISO from the [cloud-init templates](cloud-init/) and upload it to Install Media as `<vm>-cloud-init.iso`. It sets the hostname, the static address (matched to the NIC's MAC), the `ubuntu` user with the keys of the GitHub users in [`authorized_users`](../../authorized_users) and passwordless sudo, and on `gitlab0` admin SSH on port 2022, because port 22 belongs to `gitlab-sshd`.
4. Attach the disks, the seed ISO and a VirtIO NIC on `nic_attach`, then start the VM.

The image and the seed only seed a disk's first boot. Steps 2 and 3 run again only for a new root zvol, so changing a template or the image URL leaves existing VMs alone; Ansible owns them from then on. To pick up a newer image for future VMs, run `tofu apply -replace=terraform_data.ubuntu_image`.

TrueNAS gives each disk a random serial that cannot be set. `tofu output data_disk_ids` shows `gitlab0`'s data disk path in the guest; set `gitlab_data_device` in Ansible to it. The serial changes only when the data disk device is recreated.

HexOS lists these VMs under **Installed VMs**. Use it to watch them, open their consoles or power them, but change CPU, memory, autostart or names here: an edit in HexOS shows up as drift and the next apply undoes it. A VM stopped from HexOS is started again by the next apply. HexOS's **Uninstall** keeps disks it did not create, so it leaves these zvols behind unless you check them.

## Setup

Install the tools: `tofu`, `uv` (runs the script and its one dependency), `xorriso` (builds the seed ISOs) and `curl`. On macOS: `brew install xorriso`.

Create a full-admin API key in TrueNAS (user menu → **My API Keys**); `filesystem.put`, which uploads the media, requires full admin. Put it and the API address in `.private/truenas.env` at the repository root, which is gitignored:

```sh
TRUENAS_ENDPOINT=wss://10.10.40.10:444/api/current  # or the NAS's Tailscale address
TRUENAS_API_KEY=...
```

The TrueNAS interface listens on ports 81 and 444 here, because nginx has 80 and 443. Always use `wss://`: TrueNAS revokes an API key that is sent over plain `ws://` or `http://`.

Copy `terraform.tfvars.example` to `terraform.tfvars`. It sets `nic_attach` to `br1`, the bridge that holds `10.10.40.10` with the ConnectX-4 port as its member. VMs on a NIC attached straight to the port could not reach the NAS: macvtap traffic never comes back to the host. With the bridge, HexOS also drops its `mac-hexos-shim` VM gateway. State stays local in `terraform.tfstate`; both files are gitignored.

## Usage

From the repository root:

```sh
task opentofu:validate
task opentofu:plan
task opentofu:apply
```

The disposable `sshtest0` lives in its own `test` workspace, which holds nothing else, so a test never plans a change to the production VMs. (`-target` cannot do this: targeting one VM still pulls in every instance of the resources it depends on.)

```sh
cd opentofu/truenas
set -a; . ../../.private/truenas.env; set +a
tofu workspace select -or-create test
tofu apply
ssh ubuntu@10.10.40.29 'cloud-init status --wait; hostname -f; ip -br addr; ping -c1 10.10.40.10'
tofu destroy
tofu workspace select default
```

Removing a VM stops it first, because TrueNAS refuses to delete a running VM's devices, then deletes its root zvol. A data zvol, such as `gitlab0`'s, has `prevent_destroy`, so `tofu destroy` in the default workspace stops before deleting it; to remove one on purpose, delete that block first. The provider also refuses to delete a zvol that has snapshots. A seed ISO stays in Install Media, as HexOS keeps ISOs when it uninstalls a VM.
