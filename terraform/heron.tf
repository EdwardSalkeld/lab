resource "proxmox_virtual_environment_vm" "heron" {
  name        = "heron"
  description = "Standalone T3 Code host."
  node_name   = var.proxmox_node_name
  tags        = ["bird", "nixos", "dev"]

  bios          = "ovmf"
  boot_order    = ["scsi0", "ide2"]
  on_boot       = true
  scsi_hardware = "virtio-scsi-single"
  # Installer-stage VMs cannot service Proxmox guest-agent reboot requests.
  reboot_after_update = false
  started             = true

  cpu {
    cores = 4
    type  = "x86-64-v2-AES"
  }

  memory {
    dedicated = 8192
  }

  network_device {
    bridge = var.proxmox_network_bridge
  }

  efi_disk {
    datastore_id = var.proxmox_vm_datastore_id
  }

  disk {
    datastore_id = var.proxmox_vm_datastore_id
    interface    = "scsi0"
    size         = 80
    discard      = "on"
    iothread     = true
    serial       = "heron-root"
  }

  cdrom {
    file_id   = "local:iso/nixos-26.05-minimal-x86_64-linux.iso"
    interface = "ide2"
  }

  operating_system {
    type = "l26"
  }

  lifecycle {
    prevent_destroy = true
  }
}
