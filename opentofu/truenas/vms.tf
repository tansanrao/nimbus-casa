locals {
  gib = 1073741824

  # Keyed by hostname. TrueNAS VM names allow only letters, digits and _, so
  # nexus-kb's VM is nexus_kb. MACs match the seed's network config to the
  # NIC. Ubuntu VMs get cloud-init and Ansible; Talos VMs boot into
  # maintenance mode and talhelper configures them from talos_dir.
  production_vms = {
    connector0 = {
      os            = "ubuntu"
      address       = "10.10.50.21"
      nic_attach    = "br2"
      ipv4_gateway  = "10.10.50.1"
      dns_servers   = ["10.10.50.1"]
      mac           = "02:ca:5a:40:00:21"
      autostart     = true
      running       = true
      vcpus         = 2
      memory_mib    = 2048
      disk_gib      = 20
      data_disk_gib = 0
      fast          = false
      ssh_port      = 22
      talos_dir     = null
    }
    nexus-kb = {
      os            = "ubuntu"
      address       = "10.10.40.23"
      mac           = "02:ca:5a:40:00:23"
      autostart     = true
      running       = true
      vcpus         = 8
      memory_mib    = 32768
      disk_gib      = 400
      data_disk_gib = 0
      fast          = false
      ssh_port      = 22
      talos_dir     = null
    }
    # Port 22 belongs to gitlab-sshd behind HAProxy. Keep ssh_port in sync
    # with ssh_listen_port in ansible/group_vars/gitlab.yml.
    gitlab0 = {
      os            = "ubuntu"
      address       = "10.10.40.24"
      mac           = "02:ca:5a:40:00:24"
      autostart     = true
      running       = true
      vcpus         = 12
      memory_mib    = 24576
      disk_gib      = 40
      data_disk_gib = 300
      fast          = false
      ssh_port      = 2022
      talos_dir     = null
    }
    # The data disk is the openebs-lvm raw volume (any disk but the system
    # disk). Both disks sit on fast-unsafe, a single NVMe: nothing on k8s0 is
    # kept only locally, since VolSync and CloudNativePG back state up to
    # Garage and the cluster is rebuilt from Git and S3.
    k8s0 = {
      os            = "talos"
      address       = "10.10.40.40"
      mac           = "52:54:00:7f:f1:78"
      autostart     = true
      running       = true
      vcpus         = 16
      memory_mib    = 65536
      disk_gib      = 512
      data_disk_gib = 1024
      fast          = true
      ssh_port      = 0
      talos_dir     = "talos"
    }
    # Untrusted CI jobs on HOMELAB. A Cilium policy inside it
    # keeps job pods off private addresses (talos-runner/gitlab-runner).
    runner0 = {
      os            = "talos"
      address       = "10.10.40.25"
      mac           = "02:ca:5a:40:00:25"
      autostart     = true
      running       = true
      vcpus         = 24
      memory_mib    = 36864
      disk_gib      = 200
      data_disk_gib = 0
      fast          = false
      ssh_port      = 0
      talos_dir     = "talos-runner"
    }
  }

  # Disposable VMs for testing this configuration, cloud-init and the Talos
  # boot. talostest0 uses runner0's image.
  test_vms = {
    sshtest0 = {
      os            = "ubuntu"
      address       = "10.10.40.29"
      mac           = "02:ca:5a:40:00:29"
      autostart     = false
      running       = true
      vcpus         = 1
      memory_mib    = 2048
      disk_gib      = 10
      data_disk_gib = 0
      fast          = false
      ssh_port      = 22
      talos_dir     = null
    }
    talostest0 = {
      os            = "talos"
      address       = "10.10.40.28"
      mac           = "02:ca:5a:40:00:28"
      autostart     = false
      running       = true
      vcpus         = 2
      memory_mib    = 4096
      disk_gib      = 10
      data_disk_gib = 0
      fast          = false
      ssh_port      = 0
      talos_dir     = "talos-runner"
    }
  }

  homelab = {
    nic_attach   = var.nic_attach
    ipv4_gateway = var.ipv4_gateway
    dns_servers  = var.dns_servers
  }

  # The test workspace has its own state and holds only the test VMs, so a
  # test never plans a change to the production VMs. -target cannot isolate
  # one VM: it pulls in every instance of the resources a VM depends on.
  vms = terraform.workspace == "test" ? {
    for name, vm in local.test_vms : name => merge(local.homelab, vm)
    } : {
    for name, vm in local.production_vms : name => merge(local.homelab, vm)
  }
  network_config = {
    for name, vm in local.vms : name => templatefile("${path.module}/cloud-init/network-config.yaml.tftpl", {
      dns_search_domains = jsonencode([var.dns_domain])
      dns_servers        = jsonencode(vm.dns_servers)
      ipv4_cidr          = "${vm.address}/24"
      ipv4_gateway       = vm.ipv4_gateway
      mac_address        = vm.mac
    })
  }

  media_dir    = data.truenas_dataset.install_media.mountpoint
  ubuntu_image = "${local.media_dir}/ubuntu-26.04-server-cloudimg-amd64.qcow2"
  media_script = "${path.module}/scripts/truenas-vm-media.py"

  # Talos version and Image Factory schematic come from the cluster's
  # talhelper files, so Renovate's talenv.yaml bumps reach new VMs. Like the
  # Ubuntu image, they only seed a disk's first boot; upgrade running nodes
  # with task talos:upgrade-node. A test VM without a talconfig node of its
  # own uses the cluster's first node.
  talos_image_of = {
    for name, vm in local.vms : name => {
      version = yamldecode(file("${path.module}/../../${vm.talos_dir}/talenv.yaml")).talosVersion
      schematic = regex("/installer/([0-9a-f]{64})", coalesce(
        one([for node in yamldecode(file("${path.module}/../../${vm.talos_dir}/talconfig.yaml")).nodes : node.talosImageURL if node.hostname == name]),
        yamldecode(file("${path.module}/../../${vm.talos_dir}/talconfig.yaml")).nodes[0].talosImageURL,
      ))[0]
    } if vm.os == "talos"
  }
  talos_images = {
    for image in distinct(values(local.talos_image_of)) : "${image.version}-${substr(image.schematic, 0, 8)}" => merge(image, {
      path = "${local.media_dir}/talos-${image.version}-${substr(image.schematic, 0, 8)}-nocloud-amd64.qcow2"
    })
  }
  vm_image = {
    for name, vm in local.vms : name => vm.os == "ubuntu" ? local.ubuntu_image : local.talos_images["${local.talos_image_of[name].version}-${substr(local.talos_image_of[name].schematic, 0, 8)}"].path
  }
}

data "truenas_dataset" "virtual_disks" {
  name = var.virtual_disks_dataset
}

data "truenas_dataset" "fast_virtual_disks" {
  name = var.fast_virtual_disks_dataset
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

# One per Talos version and schematic in use. Each is a new file, so a bump
# never touches the image existing VMs were written from.
resource "terraform_data" "talos_image" {
  for_each = local.talos_images

  triggers_replace = [each.value.path]

  provisioner "local-exec" {
    command = "${local.media_script} image --no-checksums --url 'https://factory.talos.dev/image/${each.value.schematic}/${each.value.version}/nocloud-amd64.qcow2' --dest '${each.value.path}'"
  }
}

# Named like HexOS's own VM disks: <vm>-disk0, <vm>-disk1.
resource "truenas_zvol" "root" {
  for_each = local.vms

  name    = "${each.value.fast ? data.truenas_dataset.fast_virtual_disks.name : data.truenas_dataset.virtual_disks.name}/${each.key}-disk0"
  volsize = each.value.disk_gib * local.gib
  sparse  = true
  # A root disk goes with its VM. Without this the provider refuses to delete a
  # zvol that holds data.
  force_destroy = true
}

resource "truenas_zvol" "data" {
  for_each = { for name, vm in local.vms : name => vm if vm.data_disk_gib > 0 }

  name    = "${each.value.fast ? data.truenas_dataset.fast_virtual_disks.name : data.truenas_dataset.virtual_disks.name}/${each.key}-disk1"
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
    command = "${local.media_script} disk --image '${local.vm_image[each.key]}' --zvol '${truenas_zvol.root[each.key].name}'"
  }

  depends_on = [terraform_data.ubuntu_image, terraform_data.talos_image]
}

# Cloud-init only reads the seed on a disk's first boot, so the seed is built
# once per root disk. Later template changes apply only to rebuilt VMs;
# Ansible owns the running ones. A Talos seed has no user-data: the machine
# config holds cluster secrets, so talhelper applies it over the network
# instead of it landing in state and on the NAS.
resource "terraform_data" "seed" {
  for_each = local.vms

  triggers_replace = [truenas_zvol.root[each.key].guid]

  provisioner "local-exec" {
    command = "${local.media_script} seed --dest '${local.media_dir}/${each.key}-cloud-init.iso'"
    environment = {
      META_DATA = "instance-id: ${each.key}-${truenas_zvol.root[each.key].guid}\nlocal-hostname: ${each.key}\n"
      USER_DATA = each.value.os == "talos" ? null : templatefile("${path.module}/cloud-init/user-data.yaml.tftpl", {
        hostname            = each.key
        fqdn                = "${each.key}.${var.dns_domain}"
        ssh_authorized_keys = local.github_ssh_keys
        ssh_port            = each.value.ssh_port
        ssh_username        = var.ssh_username
      })
      NETWORK_CONFIG = local.network_config[each.key]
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
    nic_attach = each.value.nic_attach
    mac        = each.value.mac
  })
}

# The SPICE console HexOS and TrueNAS open in the browser. HexOS connects
# straight to the SPICE web port rather than through TrueNAS's /vm/display
# proxy, so it binds to every address like the VMs HexOS creates, and the
# password keeps the rest of the network out. The UIs fill it in; the
# display_passwords output has them for a SPICE client.
resource "random_password" "display" {
  for_each = local.vms

  length  = 24
  special = false
}

resource "truenas_vm_device" "display" {
  for_each = local.vms

  vm    = truenas_vm.vm[each.key].id
  order = 1300
  attributes = jsonencode({
    dtype      = "DISPLAY"
    type       = "SPICE"
    resolution = "1920x1080"
    bind       = "0.0.0.0"
    web        = true
    # TrueNAS hands out the first free port when each device is created, so
    # devices created together get the same one and their VMs refuse to
    # start. Fixed ports from the address's last octet: .24 gets 5948/5949.
    port     = 5900 + 2 * tonumber(split(".", each.value.address)[3])
    web_port = 5901 + 2 * tonumber(split(".", each.value.address)[3])
  })
  # The provider keeps secrets out of attributes, which plans show. Bump the
  # version to send a new password.
  attributes_secrets_wo         = jsonencode({ password = random_password.display[each.key].result })
  attributes_secrets_wo_version = 1
}

# Starts each VM once its devices exist, and restarts it when a device ID changes.
# A VM stopped outside OpenTofu, such as from HexOS, plans its way back to
# running. A VM with running = false is created and left off.
resource "truenas_vm_power" "vm" {
  for_each = local.vms

  vm_id   = truenas_vm.vm[each.key].id
  running = each.value.running
  restart_triggers = {
    root    = truenas_vm_device.root[each.key].id
    data    = try(truenas_vm_device.data[each.key].id, "")
    seed    = truenas_vm_device.seed[each.key].id
    nic     = truenas_vm_device.nic[each.key].id
    display = truenas_vm_device.display[each.key].id
  }

  # Destroying this resource leaves the VM running, and TrueNAS refuses to
  # delete a running VM's devices, which are destroyed next.
  provisioner "local-exec" {
    when    = destroy
    command = "${path.module}/scripts/truenas-vm-media.py stop --vm ${self.vm_id}"
  }
}
