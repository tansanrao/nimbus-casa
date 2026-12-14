output "vms" {
  description = "Each VM's TrueNAS name and ID, and its address."
  value = {
    for name, vm in local.vms : name => {
      truenas_name = truenas_vm.vm[name].name
      truenas_id   = truenas_vm.vm[name].id
      address      = vm.address
    }
  }
}

# The resource keeps only the attributes set in vms.tf; this reads back the
# serial TrueNAS assigned.
data "truenas_vm_device" "data" {
  for_each = truenas_vm_device.data
  id       = each.value.id
}

output "data_disk_ids" {
  description = "Each data disk's path in its guest. Set gitlab_data_device in Ansible to gitlab0's."
  value = {
    for name, device in data.truenas_vm_device.data :
    name => "/dev/disk/by-id/virtio-${jsondecode(device.attributes).serial}"
  }
}

output "display_passwords" {
  description = "SPICE console password for each VM, for a SPICE client. The HexOS and TrueNAS consoles fill it in themselves."
  value       = { for name, p in random_password.display : name => p.result }
  sensitive   = true
}
