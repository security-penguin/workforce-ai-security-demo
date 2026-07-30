# Inputs for the Workforce-AI-Security demo stack (ADR-I023). The Proxmox API secret and the
# Tailscale OAuth creds are consumed by the providers via env vars / dedicated-client vars (see
# versions.tf). The local-admin password is the one app-level secret this stack DOES model (the
# operator RDPs in as this account) — sensitive, env-only.

variable "proxmox_endpoint" {
  description = <<-EOT
    HTTPS URL of the Proxmox API endpoint — a node's MagicDNS FQDN, e.g.
    https://YOUR-NODE.YOUR-TAILNET.ts.net:8006. MUST be the FQDN (the Tailscale API cert's only
    SAN). Pinned in shared.auto.tfvars. Not a secret.
  EOT
  type        = string
}

variable "proxmox_node_addresses" {
  description = "SSH address per Proxmox node, keyed by the CLUSTER NODE NAME (pvecm nodes), value = its Tailscale IP. Pinned in shared.auto.tfvars."
  type        = map(string)
}

variable "proxmox_node" {
  description = <<-EOT
    Proxmox CLUSTER node to host this VM. Default 'your Proxmox node' (YOUR-NODE) — the Win11-capable node
    the golden template is built on (i7-9700, on Win11's supported-CPU list; OVMF + swtpm present).
    The Windows VM is heavier than the Linux demo VMs; confirm free capacity (`pvesh get /nodes` or
    the UI) before apply. If you move nodes, template_vm_id must move with it (the template lives on
    a specific node).
  EOT
  type        = string
  default     = "YOUR-NODE"
}

variable "template_vm_id" {
  description = "Proxmox VM ID of the Windows 11 golden template to clone (built by packer/windows11-template). 9100 on your Proxmox node. Must exist on var.proxmox_node before apply."
  type        = number
  default     = 9100
}

variable "vm_id" {
  description = "Proxmox VM ID for this demo VM (cluster-unique). 153 — next free after checkpoint-mgmt (150), soc-router (151), lakera (152)."
  type        = number
  default     = 153
}

variable "vm_name" {
  description = "VM / Proxmox display name and Tailscale hostname."
  type        = string
  default     = "workforce-ai-security-demo"
}

variable "vcpus" {
  description = "vCPU cores. 4 is comfortable for a Windows 11 desktop running one headed Chromium."
  type        = number
  default     = 4
}

variable "memory_mb" {
  description = "RAM (MiB). 8192 — Windows 11 + a headed browser; the node has headroom."
  type        = number
  default     = 8192
}

variable "root_disk_size_gb" {
  description = "Root disk size in GB (grows the cloned template disk). 64 fits Windows + Python/Playwright/Chromium + the demo payload."
  type        = number
  default     = 64
}

variable "root_datastore_id" {
  description = "Proxmox datastore ID for the root disk. local-lvm (lvmthin, ~1.8 TB free on your Proxmox node)."
  type        = string
  default     = "local-lvm"
}

variable "iso_datastore_id" {
  description = "Proxmox datastore ID that accepts ISO uploads (content type 'iso'). local — where the tofu-built payload ISO is uploaded and attached as a CD."
  type        = string
  default     = "local"
}

variable "snippets_datastore_id" {
  description = "Proxmox datastore ID that has the Snippets content type enabled (for the Cloudbase-Init userdata). local."
  type        = string
  default     = "local"
}

# ── Windows local admin (RDP) ─────────────────────────────────────────────────
variable "windows_admin_username" {
  description = "Local administrator account name on the demo VM (Cloudbase-Init sets its password from var.windows_admin_password on first boot, overwriting the template's build-time password). Operators RDP in as this account over the tailnet."
  type        = string
  default     = "Administrator"
}

variable "windows_admin_password" {
  description = <<-EOT
    Password for windows_admin_username on the demo VM. Supplied via TF_VAR_windows_admin_password
    from the operator's break-glass/1Password-sourced shell — sensitive, never committed, never CI.
    Passed to Cloudbase-Init via the cloud-init user_account so it is set on first boot; this is what
    replaces the template's throwaway build-time password (ADR-I023 security notes). Use a strong
    per-POV value that meets Windows complexity rules.
  EOT
  type        = string
  sensitive   = true
}

# ── Check Point agent installer (operator-dropped per POV, gitignored) ────────
variable "cp_installer_filename" {
  description = <<-EOT
    Filename of the Check Point Workforce-AI-Security agent installer the operator drops into this
    stack's gitignored files/ dir per POV (e.g. 'HarmonyEndpoint.msi' or 'cp-agent-setup.exe'). Baked
    into the payload ISO and installed by Setup.ps1. Empty string = no installer this build (Setup.ps1
    logs and skips the install — useful for dry-running the browser automation). Exact filename +
    silent switches vary by CP product/version — confirm per POV.
  EOT
  type        = string
  default     = ""
}

variable "cp_installer_silent_args" {
  description = <<-EOT
    Silent-install arguments Setup.ps1 passes to the CP installer. For an MSI, the default
    '/qn /norestart' is applied by Setup.ps1's msiexec path; for an EXE, set the vendor's silent
    switch here (e.g. '/S' or '/silent /norestart'). Setup.ps1 chooses msiexec vs direct-exec by the
    installer's extension. Ignored when cp_installer_create_msi = true. Confirm the exact switches
    for the specific CP package per POV.
  EOT
  type        = string
  default     = ""
}

variable "cp_installer_create_msi" {
  description = <<-EOT
    Set TRUE for the Check Point Workforce AI Security installer (CheckPoint_Installer.exe), which is
    NOT directly silent-installable: it first GENERATES an MSI via `<exe> /CreateMsi` (producing
    EPS.msi), which Setup.ps1 then installs with `msiexec /i EPS.msi /qn /norestart`. Leave false for
    a plain .msi or an EXE that self-silent-installs via cp_installer_silent_args.
  EOT
  type        = bool
  default     = false
}

# ── Standard stack secrets / tailnet ──────────────────────────────────────────
variable "environment" {
  description = "Environment name; flows into Proxmox VM tags."
  type        = string
  default     = "dev"
}

variable "state_passphrase" {
  description = <<-EOT
    Passphrase for OpenTofu state + plan encryption (PBKDF2 -> AES-GCM). Supplied via
    TF_VAR_state_passphrase from the operator's break-glass-sourced shell — never committed, never
    CI. Identical passphrase across all stacks.
  EOT
  type        = string
  sensitive   = true
}

# ── Tailscale (OPTIONAL, off by default) ──────────────────────────────────────
# Tailscale gives the operator private RDP to the VM with no public inbound. It is entirely optional:
# with it off, reach the VM via the Proxmox console, your own LAN/VPN, or the Cloudflare browser-RDP
# path (ADR-I024). Turn it on only if you have a tailnet.
variable "tailscale_enabled" {
  description = <<-EOT
    Join the demo VM to your Tailscale tailnet on first boot (tagged tag:demo) so operators can RDP to
    it privately. DEFAULT false - the demo works without it. To enable: set true, supply
    tailscale_oauth_client_id/_secret (env-only, see secrets.op.env.example) from an OAuth client
    scoped to tag:demo, and make sure your tailnet ACL lets your identity reach tag:demo on 3389.
  EOT
  type        = bool
  default     = false
}

variable "tailscale_oauth_client_id" {
  description = <<-EOT
    OAuth client ID used to mint the tag:demo bootstrap key. Only needed when
    tailscale_enabled = true. Create the client in the Tailscale admin console (Settings -> OAuth
    clients) scoped to tag:demo ONLY - a client carrying several tags rejects a single-tag request
    ("requested tags [...] are invalid or not permitted"). Supply via TF_VAR_tailscale_oauth_client_id.
  EOT
  type        = string
  default     = ""
}

variable "tailscale_oauth_client_secret" {
  description = "OAuth client secret for the client above. Only needed when tailscale_enabled = true. Supply via TF_VAR_tailscale_oauth_client_secret - never committed."
  type        = string
  default     = ""
  sensitive   = true
}
# ── Cloudflare Access / web-RDP tunnel (ADR-I024) ─────────────────────────────
# Per-POV cloudflared tunnel + Zero Trust Access app/policy + DNS CNAME that give TEAM MEMBERS
# authenticated, browser-rendered RDP to the demo VM over the public Cloudflare edge (no tailnet, no
# native client). Only the API token is a secret (env-only); the rest are non-secret and pinned in
# shared.auto.tfvars. See cloudflare.tf and the stack README.
variable "cloudflare_enabled" {
  description = <<-EOT
    Stand up the optional Cloudflare edge so people can reach the VM's RDP in a browser, authenticated
    at Cloudflare Access, with nothing to install. DEFAULT false - the demo does not need it; reach the
    VM via the Proxmox console or your own LAN/VPN. Enabling it needs an active Cloudflare zone, Zero
    Trust with at least one login method, and cloudflare_api_token (Account -> Cloudflare Tunnel:Edit,
    Access: Apps and Policies:Edit, Access: Infrastructure Targets:Edit; Zone -> DNS:Edit).
  EOT
  type        = bool
  default     = false
}

variable "cloudflare_api_token" {
  description = <<-EOT
    Cloudflare API token for this stack — scopes: Account → Cloudflare Tunnel:Edit + Access: Apps and
    Policies:Edit, Zone → DNS:Edit on example.com (the canonical Terraform-tunnel scope set). This one
    token creates the tunnel, mints/reads its token, writes the DNS CNAME, and manages the Access
    app + policy. Supplied via TF_VAR_cloudflare_api_token from the operator's break-glass/1Password-
    sourced shell — sensitive, never committed, never CI.
  EOT
  type        = string
  sensitive   = true
  default     = ""
}

variable "cloudflare_account_id" {
  description = "Cloudflare account ID that owns the tunnel + Access app (the account that owns example.com). Not a secret — pinned in shared.auto.tfvars."
  type        = string
  default     = ""
}

variable "cloudflare_zone_id" {
  description = "Zone ID of the DNS zone the rdp_web_hostname lives under (example.com). Used for the tunnel CNAME. Not a secret — pinned in shared.auto.tfvars. Confirm example.com is an ACTIVE zone in cloudflare_account_id before apply."
  type        = string
  default     = ""
}

variable "cloudflare_zone" {
  description = "DNS zone name the rdp_web_hostname lives under. Non-secret; documentation/consistency companion to cloudflare_zone_id."
  type        = string
  default     = "example.com"
}

variable "rdp_web_hostname" {
  description = <<-EOT
    Public hostname (under cloudflare_zone) routed through the tunnel to the VM's RDP endpoint, e.g.
    workforce-ai-security-demo.example.com. Fronts the Cloudflare Access application; team members
    open https://<this> and authenticate at the edge. Default matches the default vm_name (Terraform
    variables cannot reference other variables, so this is a plain default — keep it in sync with
    vm_name, or override both in shared.auto.tfvars).
  EOT
  type        = string
  default     = "workforce-ai-security-demo.example.com"
}

variable "access_allowed_emails" {
  description = "Exact emails allowed through the Cloudflare Access policy fronting rdp_web_hostname (least privilege — the demo is per-POV). At least one of access_allowed_emails / access_allowed_domains should be non-empty, or no team member can authenticate. Non-secret; pin in shared.auto.tfvars."
  type        = list(string)
  default     = []
}

variable "access_allowed_domains" {
  description = "Email DOMAINS allowed through the Cloudflare Access policy (e.g. a customer's domain for a POV). ORed with access_allowed_emails. Use with care — a domain rule admits everyone at that domain. Non-secret; pin in shared.auto.tfvars."
  type        = list(string)
  default     = []
}

variable "access_allowed_idps" {
  description = "Cloudflare Access IdP IDs to restrict login to (from the Zero Trust org's configured login methods). Empty = all configured IdPs offered. When exactly one is set, the app auto-redirects to it (skips the chooser). Non-secret; pin in shared.auto.tfvars."
  type        = list(string)
  default     = []
}

variable "access_session_duration" {
  description = "Cloudflare Access session duration for the web-RDP app (how long before re-auth). Kept short by default for a privileged-access app; tune per security review (ADR-I024). MFA is enforced at the IdP (Azure AD), not in this stack."
  type        = string
  default     = "2h"
}

variable "rdp_target_ip" {
  description = <<-EOT
    FALLBACK/override for the browser-RDP Target IP. Normally leave empty: cloudflare.tf discovers the
    VM's real LAN IPv4 from the QEMU guest agent (local.vm_rdp_ip) and routes a /32 to it. Set this
    only if the agent can't report the IP (then apply after the VM has an address). Non-secret.
  EOT
  type        = string
  default     = ""
}
