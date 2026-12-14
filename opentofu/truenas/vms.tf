locals {
  gib = 1073741824

  # Keyed by hostname. TrueNAS VM names allow only letters, digits and _, so
  # nexus-kb's VM is nexus_kb. MACs are locally administered and match the
  # cloud-init network config to the NIC.
  production_vms = {
    connector0 = {
      address       = "10.10.40.21"
      mac           = "02:ca:5a:40:00:21"
      autostart     = true
      vcpus         = 2
      memory_mib    = 2048
      disk_gib      = 20
      data_disk_gib = 0
      ssh_port      = 22
    }
    nexus-kb = {
      address       = "10.10.40.23"
      mac           = "02:ca:5a:40:00:23"
      autostart     = true
      vcpus         = 8
      memory_mib    = 16384
      disk_gib      = 400
      data_disk_gib = 0
      ssh_port      = 22
    }
    # Port 22 belongs to gitlab-sshd behind HAProxy. Keep ssh_port in sync
    # with ssh_listen_port in ansible/group_vars/gitlab.yml.
    gitlab0 = {
      address       = "10.10.40.24"
      mac           = "02:ca:5a:40:00:24"
      autostart     = true
      vcpus         = 12
      memory_mib    = 24576
      disk_gib      = 40
      data_disk_gib = 300
      ssh_port      = 2022
    }
  }

  # Disposable VM for testing this configuration and cloud-init changes.
  test_vms = {
    sshtest0 = {
      address       = "10.10.40.29"
      mac           = "02:ca:5a:40:00:29"
      autostart     = false
      vcpus         = 1
      memory_mib    = 2048
      disk_gib      = 10
      data_disk_gib = 0
      ssh_port      = 22
    }
  }

  # The test workspace has its own state and holds only the test VM, so a
  # test never plans a change to the production VMs. -target cannot isolate
  # one VM: it pulls in every instance of the resources a VM depends on.
  vms = terraform.workspace == "test" ? local.test_vms : local.production_vms

  media_dir    = data.truenas_dataset.install_media.mountpoint
  ubuntu_image = "${local.media_dir}/ubuntu-26.04-server-cloudimg-amd64.qcow2"
  media_script = "${path.module}/scripts/truenas-vm-media.py"
}

data "truenas_dataset" "virtual_disks" {
  name = var.virtual_disks_dataset
}

data "truenas_dataset" "install_media" {
  name = var.install_media_dataset
}

# New VMs start from this copy. Replace it to pick up a newer image:
# tofu apply -replace=terraform_data.ubuntu_image
resource "terraform_data" "ubuntu_image" {
  triggers_replace = [var.ubuntu_image_url]

  provisioner "local-exec" {
    command = "${local.media_script} image --url '${var.ubuntu_image_url}' --dest '${local.ubuntu_image}'"
  }
}

# Named like HexOS's own VM disks: <vm>-disk0, <vm>-disk1.
resource "truenas_zvol" "root" {
  for_each = local.vms

  name    = "${data.truenas_dataset.virtual_disks.name}/${each.key}-disk0"
  volsize = each.value.disk_gib * local.gib
  sparse  = true
  # A root disk goes with its VM. Without this the provider refuses to delete a
  # zvol that holds data.
  force_destroy = true
}

resource "truenas_zvol" "data" {
  for_each = { for name, vm in local.vms : name => vm if vm.data_disk_gib > 0 }

  name    = "${data.truenas_dataset.virtual_disks.name}/${each.key}-disk1"
  volsize = each.value.data_disk_gib * local.gib
  sparse  = true

  # Holds the only live copy of the VM's data, such as GitLab's repositories
  # and database. To remove it on purpose, delete this block first.
  lifecycle {
    prevent_destroy = true
  }
}

# Writes the cloud image onto a new root zvol. Only a new zvol, whose guid is
# new, runs it again; the script refuses a zvol a VM uses or that holds data.
resource "terraform_data" "root_image" {
  for_each = local.vms

  triggers_replace = [truenas_zvol.root[each.key].guid]

  provisioner "local-exec" {
    command = "${local.media_script} disk --image '${local.ubuntu_image}' --zvol '${truenas_zvol.root[each.key].name}'"
  }

  depends_on = [terraform_data.ubuntu_image]
}

# Cloud-init only reads the seed on a disk's first boot, so the seed is built
# once per root disk. Later template changes apply only to rebuilt VMs;
# Ansible owns the running ones.
resource "terraform_data" "seed" {
  for_each = local.vms

  triggers_replace = [truenas_zvol.root[each.key].guid]

  provisioner "local-exec" {
    command = "${local.media_script} seed --dest '${local.media_dir}/${each.key}-cloud-init.iso'"
    environment = {
      META_DATA = "instance-id: ${each.key}-${truenas_zvol.root[each.key].guid}\nlocal-hostname: ${each.key}\n"
      USER_DATA = templatefile("${path.module}/cloud-init/user-data.yaml.tftpl", {
        hostname            = each.key
        fqdn                = "${each.key}.${var.dns_domain}"
        ssh_authorized_keys = local.github_ssh_keys
        ssh_port            = each.value.ssh_port
        ssh_username        = var.ssh_username
      })
      NETWORK_CONFIG = templatefile("${path.module}/cloud-init/network-config.yaml.tftpl", {
        dns_search_domains = jsonencode([var.dns_domain])
        dns_servers        = jsonencode(var.dns_servers)
        ipv4_cidr          = "${each.value.address}/24"
        ipv4_gateway       = var.ipv4_gateway
        mac_address        = each.value.mac
      })
    }
  }

}

resource "truenas_vm" "vm" {
  for_each = local.vms

  name             = replace(each.key, "-", "_")
  description      = "${each.key}.${var.dns_domain} (${each.value.address}). Managed by OpenTofu in opentofu/truenas."
  vcpus            = each.value.vcpus
  cores            = 1
  threads          = 1
  memory           = each.value.memory_mib
  cpu_mode         = "HOST-PASSTHROUGH"
  bootloader       = "UEFI"
  time             = "UTC"
  autostart        = each.value.autostart
  shutdown_timeout = 90
}

resource "truenas_vm_device" "root" {
  for_each = local.vms

  vm    = truenas_vm.vm[each.key].id
  order = 1000
  attributes = jsonencode({
    dtype = "DISK"
    path  = "/dev/zvol/${replace(truenas_zvol.root[each.key].name, " ", "+")}"
    type  = "VIRTIO"
  })

  # Attach only after the image is written; a rewritten disk is reattached.
  lifecycle {
    replace_triggered_by = [terraform_data.root_image[each.key]]
  }
}

# TrueNAS assigns a random, read-only serial. The guest sees the disk as
# /dev/disk/by-id/virtio-<serial>; the data_disk_ids output gives the path.
resource "truenas_vm_device" "data" {
  for_each = truenas_zvol.data

  vm    = truenas_vm.vm[each.key].id
  order = 1001
  attributes = jsonencode({
    dtype = "DISK"
    path  = "/dev/zvol/${replace(each.value.name, " ", "+")}"
    type  = "VIRTIO"
  })
}

resource "truenas_vm_device" "seed" {
  for_each = local.vms

  vm    = truenas_vm.vm[each.key].id
  order = 1100
  attributes = jsonencode({
    dtype = "CDROM"
    path  = "${local.media_dir}/${each.key}-cloud-init.iso"
  })

  lifecycle {
    replace_triggered_by = [terraform_data.seed[each.key]]
  }
}

resource "truenas_vm_device" "nic" {
  for_each = local.vms

  vm    = truenas_vm.vm[each.key].id
  order = 1200
  attributes = jsonencode({
    dtype      = "NIC"
    type       = "VIRTIO"
    nic_attach = var.nic_attach
    mac        = each.value.mac
  })
}

# Starts each VM once its devices exist, and restarts it when one changes.
# A VM stopped outside OpenTofu, such as from HexOS, plans its way back to
# running.
resource "truenas_vm_power" "vm" {
  for_each = local.vms

  vm_id   = truenas_vm.vm[each.key].id
  running = true
  restart_triggers = {
    root = truenas_vm_device.root[each.key].id
    data = try(truenas_vm_device.data[each.key].id, "")
    seed = truenas_vm_device.seed[each.key].id
    nic  = truenas_vm_device.nic[each.key].id
  }

  # Destroying this resource leaves the VM running, and TrueNAS refuses to
  # delete a running VM's devices, which are destroyed next.
  provisioner "local-exec" {
    when    = destroy
    command = "${path.module}/scripts/truenas-vm-media.py stop --vm ${self.vm_id}"
  }
}
