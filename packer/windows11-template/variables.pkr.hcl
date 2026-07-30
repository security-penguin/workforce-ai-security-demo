# Input variables for the Windows 11 Pro golden-template Packer build (ADR-I023).
#
# SECRETS ARE ENV-ONLY, matching the rest of the estate (see secrets.op.env.example): the
# Proxmox API token and the build-time admin password are `PKR_VAR_*` environment variables,
# never committed. Everything non-secret is pinned in windows11.auto.pkrvars.hcl (copy the
# .example, fill the two ISO checksums, commit nothing). Packer auto-loads *.auto.pkrvars.hcl.
#
# There is deliberately NO default for the two secrets (token, admin_password) — Packer errors
# out rather than silently building with an empty credential.

# ── Proxmox connection ────────────────────────────────────────────────────────
variable "proxmox_url" {
  type        = string
  description = "Proxmox API endpoint, e.g. https://YOUR-NODE.YOUR-TAILNET.ts.net:8006/api2/json. MUST be the node's MagicDNS FQDN (the Tailscale API cert's only SAN)."
}

variable "proxmox_insecure" {
  type        = bool
  description = "Skip TLS verification of the Proxmox API cert. true today (the node serves a Tailscale-issued cert the toolbox doesn't trust by default — same as the tofu stacks' provider `insecure = true`)."
  default     = true
}

variable "proxmox_token_id" {
  type        = string
  description = "Proxmox API token ID in `user@realm!tokenname` form, e.g. root@pam!tofu. Non-secret (the secret is the token value below)."
}

variable "proxmox_token_secret" {
  type        = string
  description = "Proxmox API token secret (the UUID). Supplied via PKR_VAR_proxmox_token_secret — never committed. Resolve from 1Password (crux-proxmox-tofu-token) on the host."
  sensitive   = true
}

variable "proxmox_node" {
  type        = string
  description = "Proxmox cluster node to build ON. your Proxmox node (YOUR-NODE) — an OptiPlex 7070 / i7-9700, confirmed on Windows 11's supported-CPU list, with OVMF + swtpm present and ~1.8 TB free on local-lvm."
  default     = "YOUR-NODE"
}

# ── Template identity ─────────────────────────────────────────────────────────
variable "template_vm_id" {
  type        = number
  description = "VM ID the build creates and converts to a template. 9100 — deliberately in the 9xxx template range but clear of the Ubuntu cloud-init templates (9000-9003). Packer destroys+recreates this ID on each run, so it doubles as the scratch ID during iteration."
  default     = 9100
}

variable "template_name" {
  type        = string
  description = "Name of the resulting Proxmox template."
  default     = "windows11-pro-template"
}

variable "template_description" {
  type        = string
  description = "Description stamped on the template (shown in the Proxmox UI)."
  default     = "Windows 11 Pro golden template (ADR-I023). Built by packer/windows11-template. UEFI+SecureBoot+TPM2.0, virtio drivers, Cloudbase-Init, sysprep /generalize. Cloned per-POV by tofu/stacks/44-workforce-ai-security-demo."
}

# ── ISOs (operator-supplied, staged on the node's `local` datastore) ──────────
variable "iso_storage_pool" {
  type        = string
  description = "Proxmox storage that holds ISOs and can build the answer-file ISO. `local` (dir-backed) on your Proxmox node has the ISO/snippets content types enabled."
  default     = "local"
}

variable "windows_iso_file" {
  type        = string
  description = <<-EOT
    Proxmox volume ID of the Windows 11 ISO, e.g. local:iso/Win11_24H2_English_x64.iso. Use the
    STANDARD multi-edition ISO Microsoft distributes for free (microsoft.com/software-download/windows11)
    — no volume/Enterprise/special media needed. The operator downloads it (this repo never fetches
    or commits it — it's ~6 GB of copyrighted media) and uploads it to the node's `local` ISO store.
    Activation is deferred, so no product key is required (see README).
  EOT
}

variable "windows_iso_checksum" {
  type        = string
  description = "Checksum of the Windows ISO, `sha256:<hex>`. Fill after computing it on the ISO you uploaded (README §ISOs). Packer verifies the staged ISO against this before building."
}

variable "virtio_iso_file" {
  type        = string
  description = "Proxmox volume ID of the virtio-win ISO (Fedora project, freely downloadable), e.g. local:iso/virtio-win-0.1.285.iso. Pinned version in the .example + README."
}

variable "virtio_iso_checksum" {
  type        = string
  description = "Checksum of the virtio-win ISO, `sha256:<hex>`. Fill from the Fedora project's published CHECKSUM after download (README §ISOs)."
}

# ── VM shape (Windows 11 hardware requirements — see ADR-I023) ────────────────
variable "cpu_type" {
  type        = string
  description = "vCPU type. `host` (full passthrough) so the guest sees the physical i7-9700, which passes Windows 11's CPU check. Same live-migration tradeoff as 41-onprem-checkpoint / 43-lakera-guard-demo. Do NOT change to a generic type — a masked CPU fails Win11 Setup's hardware gate."
  default     = "host"
}

variable "machine" {
  type        = string
  description = "QEMU machine type. q35 — required for the modern PCIe/UEFI topology Windows 11 expects."
  default     = "q35"
}

variable "cores" {
  type        = number
  description = "vCPU cores for the BUILD VM (the clone's cores are set independently by the tofu stack)."
  default     = 4
}

variable "sockets" {
  type        = number
  default     = 1
}

variable "memory" {
  type        = number
  description = "Build VM RAM (MiB). 8192 — comfortable for Windows 11 Setup; the node has ~29 GB free."
  default     = 8192
}

variable "disk_size" {
  type        = string
  description = "OS disk size for the template. 64G — a Win11 base + Python/Playwright/Chromium the demo layers on later fits with headroom."
  default     = "64G"
}

variable "os_storage_pool" {
  type        = string
  description = "Proxmox storage for the OS disk. local-lvm (lvmthin, ~1.8 TB free on your Proxmox node)."
  default     = "local-lvm"
}

variable "efi_storage_pool" {
  type        = string
  description = "Storage for the EFI vars disk (tiny). local-lvm."
  default     = "local-lvm"
}

variable "tpm_storage_pool" {
  type        = string
  description = "Storage for the TPM state (tiny). local-lvm."
  default     = "local-lvm"
}

variable "bridge" {
  type        = string
  description = "Linux bridge for the build VM NIC. vmbr0 (DHCP, real egress) — the build downloads Cloudbase-Init + the QEMU guest agent over this."
  default     = "vmbr0"
}

# ── Build-time local admin (WinRM handshake only — NOT a production credential) ─
variable "admin_username" {
  type        = string
  description = "Local admin account the autounattend creates and Packer connects to over WinRM DURING THE BUILD ONLY. sysprep /generalize wipes machine-specific state; the per-POV demo VM sets its own admin password later via tofu -> Cloudbase-Init. See ADR-I023 security notes."
  default     = "Administrator"
}

variable "admin_password" {
  type        = string
  description = <<-EOT
    Build-time WinRM password for admin_username. Supplied via PKR_VAR_admin_password — never
    committed. Rendered into autounattend.xml at build time (cd_content + templatefile), so no
    password ever lands in git. This credential is BUILD-SCOPE: it authenticates Packer's WinRM
    session to the throwaway build VM and is invalidated by sysprep /generalize. Use a fresh
    throwaway value; the real per-POV admin password is a separate, sensitive tofu variable.
  EOT
  sensitive   = true
}

variable "winrm_timeout" {
  type        = string
  description = "How long Packer waits for WinRM to come up after Windows Setup completes (first boot + specialize can be slow). 45m is generous; tighten once build timings are known."
  default     = "45m"
}

variable "cloudbase_init_msi_url" {
  type        = string
  description = "Download URL for the Cloudbase-Init MSI (the Windows cloud-init equivalent). Pinned stable build; the install script verifies its sha256. See README to bump."
  default     = "https://www.cloudbase.it/downloads/CloudbaseInitSetup_1_1_4_x64.msi"
}

variable "cloudbase_init_msi_sha256" {
  type        = string
  description = "sha256 of the pinned Cloudbase-Init MSI. Fill from the vendor download (README §Cloudbase-Init). The install-cloudbase-init.ps1 provisioner refuses to install on mismatch."
  default     = ""
}
