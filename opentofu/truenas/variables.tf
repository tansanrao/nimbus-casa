variable "nic_attach" {
  description = "Host network interface the VMs' NICs attach to, on HOMELAB (TrueNAS: Network > Interfaces)."
  type        = string
}

# HexOS's Virtualization locations (Settings > Locations). HexOS creates
# these datasets; OpenTofu only looks them up.
variable "virtual_disks_dataset" {
  description = "HexOS Virtual Disks location, where VM zvols go."
  type        = string
  default     = "SSDs/vmdisks"
}

variable "install_media_dataset" {
  description = "HexOS Install Media location, where the cloud image and seed ISOs go. HexOS lists only ISOs directly in it."
  type        = string
  default     = "tank/vm-install-media"
}

variable "ubuntu_image_url" {
  description = "Ubuntu 26.04 cloud image. Its directory must have a SHA256SUMS file. Only new VMs use it."
  type        = string
  default     = "https://cloud-images.ubuntu.com/resolute/current/resolute-server-cloudimg-amd64.img"
}

variable "ipv4_gateway" {
  description = "HOMELAB default gateway."
  type        = string
  default     = "10.10.40.1"
}

variable "dns_servers" {
  description = "DNS servers for the VMs."
  type        = list(string)
  default     = ["10.10.40.1", "1.1.1.1"]
}

variable "dns_domain" {
  description = "DNS search domain and the domain of each VM's FQDN."
  type        = string
  default     = "kbcb.tansanrao.net"
}

variable "ssh_username" {
  description = "Login user cloud-init creates, with the authorized_users keys. Ansible logs in as this user."
  type        = string
  default     = "ubuntu"
}

variable "fast_virtual_disks_dataset" {
  description = "Dataset on the single-NVMe fast-unsafe pool for the disks of VMs that trade redundancy for speed (fast = true), such as k8s0, which is rebuilt from Git and S3."
  type        = string
  default     = "fast-unsafe/vmdisks"
}
