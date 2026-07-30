# cloudflare.tf — OPTIONAL browser-rendered RDP to the demo VM, gated by var.cloudflare_enabled
# (DEFAULT false: nothing in this file is created unless you turn it on, and the demo does not need it).
#
# When enabled, someone with no tailnet and no RDP client can reach the VM's desktop in a browser after
# authenticating at Cloudflare Access. Requires an active Cloudflare zone + Zero Trust with a login
# method, and an API token (see var.cloudflare_api_token for the exact scopes).
#
# MODEL (Cloudflare browser-rendered RDP, GA 2025-09): this is NOT an rdp:// ingress and it does NOT
# use a certificate/CA logon (that is the SSH "Access for Infrastructure" path). Validated end-to-end
# against a live VM with the Check Point agent running. Browser RDP =
#   - a remotely-managed cloudflared tunnel with WARP-ROUTING enabled (config_src = "cloudflare");
#   - a per-POV, ISOLATED VIRTUAL NETWORK + a /32 ROUTE to the VM's real LAN IP. It MUST be its own
#     vnet, not the account default vnet: the default vnet drives account-wide WARP/device routing, so
#     the VM's route there captured cloudflared's own local RDP connection (WSA 10013 permission denied);
#   - an Access infrastructure TARGET (hostname + that IP/vnet); the app matches it by hostname;
#   - an Access APPLICATION of type "rdp" with target_criteria {protocol="RDP", port=3389} (this is the
#     browser-RDP enablement) + an allow POLICY whose connection_rules.rdp controls clipboard;
#   - a DNS CNAME on example.com for the public hostname.
# Connect via the App Launcher's TARGET tile (or /rdp/<vnet-id>/<ip>/3389 - never the bare domain).
# The user passes Access (SSO/MFA), then types the Windows username+password (.\Administrator) in the
# browser - Cloudflare renders the session with NTLM; no cert is installed on the VM.
#
# The tunnel TOKEN is the injected secret (analogous to the Tailscale authkey): read from the token
# data source, passed into the Cloudbase-Init userdata via templatefile() in main.tf, consumed on the
# VM by `cloudflared service install <token>`. Cloudflare auto-generates the credential (nothing
# pre-shared is committed).

# Per-POV cloudflared tunnel. config_src = "cloudflare" makes it REMOTELY managed: config lives on
# Cloudflare (the _config resource below), so the VM needs only the token — no config.yml.
resource "cloudflare_zero_trust_tunnel_cloudflared" "vm" {
  count = var.cloudflare_enabled ? 1 : 0

  account_id = var.cloudflare_account_id
  name       = "vm-rdp-${var.vm_name}"
  config_src = "cloudflare"
}

# The tunnel token — the injected secret. In v5 it is NOT an attribute of the tunnel resource; read it
# from this data source's .token (sensitive) and hand it to the userdata (main.tf templatefile map).
data "cloudflare_zero_trust_tunnel_cloudflared_token" "vm" {
  count = var.cloudflare_enabled ? 1 : 0

  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.vm[0].id
}

# Per-POV virtual network. The target + route share THIS isolated vnet rather than the account's
# DEFAULT vnet: the default vnet drives account-wide WARP/device routing, so putting this VM's
# 10.0.0.x route there let it capture cloudflared's own local RDP connection (WSA 10013). An isolated
# per-POV vnet keeps the route scoped to this tunnel only - and is the right cattle design anyway.
resource "cloudflare_zero_trust_tunnel_cloudflared_virtual_network" "vm" {
  count = var.cloudflare_enabled ? 1 : 0

  account_id = var.cloudflare_account_id
  name       = "vm-rdp-${var.vm_name}"
  comment    = "per-POV web-RDP vnet for ${var.vm_name} (ADR-I024)"
}

locals {
  # Browser-RDP target IP = the VM's LAN IPv4, DISCOVERED from the QEMU guest agent (main.tf enables
  # it) so this is cattle-ready with no per-POV IP to hand-set. Filter to the 10.x LAN address (not the
  # Tailscale 100.x or loopback). Falls back to var.rdp_target_ip only if the agent hasn't reported.
  vm_rdp_ip = try(
    [for ip in flatten(proxmox_virtual_environment_vm.demo.ipv4_addresses) : ip if startswith(ip, "10.")][0],
    var.rdp_target_ip
  )
}

# Tunnel config: WARP-ROUTING (not an rdp:// ingress) is what the browser-RDP Target model rides on.
# A single service-only catch-all satisfies the ingress requirement.
resource "cloudflare_zero_trust_tunnel_cloudflared_config" "vm" {
  count = var.cloudflare_enabled ? 1 : 0

  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.vm[0].id

  config = {
    warp_routing = {
      enabled = true
    }
    ingress = [
      {
        service = "http_status:404"
      },
    ]
  }
}

# Private-network /32 route to the VM's discovered LAN IP, in the per-POV vnet. cloudflared (on the VM)
# forwards tunnel traffic for this IP to the VM's own RDP listener.
resource "cloudflare_zero_trust_tunnel_cloudflared_route" "vm" {
  count = var.cloudflare_enabled ? 1 : 0

  account_id         = var.cloudflare_account_id
  tunnel_id          = cloudflare_zero_trust_tunnel_cloudflared.vm[0].id
  network            = "${local.vm_rdp_ip}/32"
  virtual_network_id = cloudflare_zero_trust_tunnel_cloudflared_virtual_network.vm[0].id
  comment            = "web-RDP route for ${var.vm_name} (ADR-I024)"
}

# The Access infrastructure Target: the VM's RDP endpoint (IP + vnet) the browser-RDP app renders.
resource "cloudflare_zero_trust_access_infrastructure_target" "vm" {
  count = var.cloudflare_enabled ? 1 : 0

  account_id = var.cloudflare_account_id
  hostname   = var.vm_name
  ip = {
    ipv4 = {
      ip_addr            = local.vm_rdp_ip
      virtual_network_id = cloudflare_zero_trust_tunnel_cloudflared_virtual_network.vm[0].id
    }
  }
}

# DNS CNAME on example.com → the tunnel (proxied so Access gates it; ttl must be 1 when proxied).
resource "cloudflare_dns_record" "vm" {
  count = var.cloudflare_enabled ? 1 : 0

  zone_id = var.cloudflare_zone_id
  name    = var.rdp_web_hostname
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.vm[0].id}.cfargotunnel.com"
  proxied = true
  ttl     = 1

  lifecycle {
    precondition {
      condition     = endswith(var.rdp_web_hostname, var.cloudflare_zone)
      error_message = "rdp_web_hostname (${var.rdp_web_hostname}) must be within cloudflare_zone (${var.cloudflare_zone})."
    }
  }
}

# Zero Trust Access allow policy — least privilege. include = allowed emails/domains (OR of identity
# rules); connection_rules.rdp allows clipboard both directions for the demo (paste is essential).
resource "cloudflare_zero_trust_access_policy" "vm_rdp" {
  count = var.cloudflare_enabled ? 1 : 0

  account_id = var.cloudflare_account_id
  name       = "vm-rdp-${var.vm_name} allow"
  decision   = "allow"

  include = concat(
    [for e in var.access_allowed_emails : { email = { email = e } }],
    [for d in var.access_allowed_domains : { email_domain = { domain = d } }],
  )

  connection_rules = {
    rdp = {
      allowed_clipboard_local_to_remote_formats = ["text"]
      allowed_clipboard_remote_to_local_formats = ["text"]
    }
  }

  lifecycle {
    precondition {
      condition     = length(var.access_allowed_emails) + length(var.access_allowed_domains) > 0
      error_message = "Set at least one of access_allowed_emails / access_allowed_domains in shared.auto.tfvars - an empty Access include list is rejected by Cloudflare."
    }
  }
}

# The self-hosted Access application on the public hostname, with target_criteria {protocol=rdp,
# port=3389} — that is what turns on BROWSER-RENDERED RDP against the target above.
resource "cloudflare_zero_trust_access_application" "vm_rdp" {
  count = var.cloudflare_enabled ? 1 : 0

  account_id                = var.cloudflare_account_id
  name                      = "vm-rdp-${var.vm_name}"
  domain                    = var.rdp_web_hostname
  type                      = "rdp"
  session_duration          = var.access_session_duration
  allowed_idps              = var.access_allowed_idps
  auto_redirect_to_identity = length(var.access_allowed_idps) == 1

  target_criteria = [{
    port     = 3389
    protocol = "RDP"
    target_attributes = {
      hostname = [var.vm_name]
    }
  }]

  policies = [{
    id         = cloudflare_zero_trust_access_policy.vm_rdp[0].id
    precedence = 1
  }]
}

output "rdp_tunnel_token" {
  description = "cloudflared tunnel token for the demo VM's web-RDP tunnel (SENSITIVE — full tunnel credential). Injected into the VM via Cloudbase-Init userdata; exposed here for debugging only."
  value       = var.cloudflare_enabled ? data.cloudflare_zero_trust_tunnel_cloudflared_token.vm[0].token : null
  sensitive   = true
}

output "rdp_web_url" {
  description = "Direct browser-RDP connect URL for team members (the App Launcher target tile builds the same one). Open it, pass Cloudflare Access (SSO/MFA), then log into Windows as .\\Administrator. NOTE: the bare hostname does NOT work - browser-RDP needs this /rdp/<vnet-id>/<ip>/<port> path."
  value       = var.cloudflare_enabled ? "https://${var.rdp_web_hostname}/rdp/${cloudflare_zero_trust_tunnel_cloudflared_virtual_network.vm[0].id}/${local.vm_rdp_ip}/3389" : null
}
