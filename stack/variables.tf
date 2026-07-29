# Inputs for the 44-workforce-ai-security-demo stack (ADR-I023). The Proxmox API secret and the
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
  description = "SSH address per Proxmox node, keyed by the CLUSTER NODE NAME (pvecm nodes), value = its Tailscale IP. Same map as 40-onprem/42-soc-router/43-lakera-guard-demo. Pinned in shared.auto.tfvars."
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

variable "tailscale_oauth_client_id" {
  description = <<-EOT
    OAuth client ID for the tag:demo-scoped client (crux-tailscale-oauth-demo-authkeys) — the SAME
    dedicated client 43-lakera-guard-demo uses, since this stack is also tag:demo-only. Supplied via
    TF_VAR_tailscale_oauth_client_id — see secrets.op.env.example. NOT the shared
    crux-tailscale-oauth-authkeys client (see versions.tf for why a single-tag request against that
    one is rejected).
  EOT
  type        = string
}

variable "tailscale_oauth_client_secret" {
  description = "OAuth client secret for the tag:demo-scoped client above. Supplied via TF_VAR_tailscale_oauth_client_secret — never committed."
  type        = string
  sensitive   = true
}
