# Kept for good: an import block does nothing once its resource is in state,
# and if the state is ever lost the next apply rebuilds it from these.
import {
  to = proxmox_virtual_environment_vm.partridge
  id = "sol/90867"
}

import {
  to = proxmox_virtual_environment_vm.magpie
  id = "sol/75280"
}

import {
  to = proxmox_virtual_environment_vm.kite
  id = "luna/41183"
}
