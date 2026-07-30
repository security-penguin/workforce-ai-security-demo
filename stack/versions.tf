# Provider + OpenTofu version pins for the demo stack (ADR-I023).
# Providers: bpg/proxmox clones + configures the VM, cloudflare/cloudflare stands up the browser-RDP
# edge, tailscale/tailscale mints the optional tag:demo bootstrap key, and null drives the local
# payload-ISO build. The stack clones the Windows 11 golden template built by packer/windows11-template.

terraform {
  required_version = ">= 1.8"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.110"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.7"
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

# Tailscale provider - only USED when var.tailscale_enabled = true (default false).
#
# NOTE: OpenTofu configures every declared provider during plan, even when count = 0 means nothing
# consumes it - so empty credentials here are a hard "credentials are empty" error rather than a no-op.
# Feed it a valid-looking placeholder when disabled: no tailscale resource exists, so no API call is
# ever made with it.
#
# When you DO enable it: use an OAuth client scoped to tag:demo ONLY. A client configured with several
# tags requires its whole tag set present on every key it mints, so a single-tag tag:demo request is
# rejected with "requested tags [...] are invalid or not permitted (400)". Credentials are passed
# explicitly (rather than via the provider's bare env-var fallback) so the stack always uses the client
# you intend, regardless of any TAILSCALE_OAUTH_* vars already in your environment.
provider "tailscale" {
  oauth_client_id     = var.tailscale_enabled ? var.tailscale_oauth_client_id : "tailscale-disabled"
  oauth_client_secret = var.tailscale_enabled ? var.tailscale_oauth_client_secret : "tailscale-disabled"
}

# Cloudflare provider (ADR-I024). In v5 there is NO account_id provider argument — account_id is passed
# per resource (see cloudflare.tf). Explicit api_token from a var (not the bare CLOUDFLARE_API_TOKEN env
# fallback) so this stack always authenticates with the token the operator injects, mirroring the
# explicit-credentials pattern used for the tailscale provider above. Token scopes: Account →
# Cloudflare Tunnel:Edit + Access: Apps and Policies:Edit, Zone -> DNS:Edit on your zone (see README).
# Same "configured even when unused" caveat as the tailscale provider above; the placeholder also has to
# satisfy the provider's own format check: 40 chars of [A-Za-z0-9_-], the shape of a real token.
provider "cloudflare" {
  api_token = var.cloudflare_enabled ? var.cloudflare_api_token : "0000000000000000000000000000000000000000"
}
