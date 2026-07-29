# Provider + OpenTofu version pins for the 44-workforce-ai-security-demo stack (ADR-I023).
# Convention source: ../43-lakera-guard-demo/versions.tf (same shape: bpg/proxmox to clone the VM,
# tailscale/tailscale to mint a tag:demo bootstrap key). This stack clones the Windows 11 golden
# template built by packer/windows11-template (VM 9100) rather than the Ubuntu cloud-init template.

terraform {
  required_version = ">= 1.8"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.110"
    }
    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.29"
    }
    # null_resource drives the local genisoimage build of the payload ISO (main.tf).
    null = {
      source  = "hashicorp/null"
      version = "~> 3.2"
    }
  }
}

provider "proxmox" {
  endpoint = var.proxmox_endpoint
  insecure = true

  ssh {
    agent    = true
    username = "root"

    dynamic "node" {
      for_each = var.proxmox_node_addresses
      content {
        name    = node.key
        address = node.value
      }
    }
  }
}

# Tailscale provider: the DEDICATED tag:demo OAuth client (crux-tailscale-oauth-demo-authkeys) —
# the SAME dedicated client 43-lakera-guard-demo uses, because this stack is also tag:demo-only.
# NOT the shared crux-tailscale-oauth-authkeys client 40-onprem/42-soc-router use: that shared
# client requires its full configured tag set (tag:k3s + tag:dev + tag:demo) present together on
# every key it mints, so a single-tag tag:demo request is rejected with "requested tags [...] are
# invalid or not permitted (400)" (confirmed live for 43). Explicit credentials here (not the bare
# env-var fallback) so this stack always uses its own client regardless of TAILSCALE_OAUTH_CLIENT_ID.
provider "tailscale" {
  oauth_client_id     = var.tailscale_oauth_client_id
  oauth_client_secret = var.tailscale_oauth_client_secret
}
