terraform {
  required_version = ">= 1.11"

  # State lives in a Cloudflare R2 bucket. The endpoint and the access key
  # come from the environment: AWS_ENDPOINT_URL_S3, AWS_ACCESS_KEY_ID and
  # AWS_SECRET_ACCESS_KEY.
  backend "s3" {
    bucket       = "infrastructure"
    key          = "lab/terraform.tfstate"
    region       = "auto"
    use_lockfile = true

    use_path_style              = true
    skip_credentials_validation = true
    skip_metadata_api_check     = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_s3_checksum            = true
  }

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "0.123.1"
    }
  }
}

provider "proxmox" {
  endpoint  = var.PROXMOXENDPOINT
  api_token = var.PROXMOXTOKEN

  # Use random VM IDs to avoid conflicts (recommended)
  random_vm_ids = true

  # SSH configuration for disk operations (importing images, etc.)
  ssh {
    agent    = true
    username = "root"
  }

  # because self-signed TLS certificate is in use
  insecure = true

}

provider "proxmox" {
  alias = "luna"

  endpoint  = coalesce(var.LUNA_PROXMOXENDPOINT, var.PROXMOXENDPOINT)
  api_token = coalesce(var.LUNA_PROXMOXTOKEN, var.PROXMOXTOKEN)

  random_vm_ids = true

  ssh {
    agent    = true
    username = "root"
  }

  insecure = true
}
