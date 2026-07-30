# Standalone Proxmox VM for the Check Point Workforce AI Security
# POV demo (ADR-I023).
#
# Clones the Windows 11 golden template (VM 9100, built by packer/windows11-template) into a fresh
# per-POV VM. First-boot config runs via Cloudbase-Init (the Windows cloud-init), and a payload ISO
# (built here from the committed payload/ plus your CP installer) is attached as a data CD.
#
# Provisioning split (ADR-I023):
#   - tofu (this stack): the VM shell + a payload ISO + a SECRET-BEARING Cloudbase-Init userdata
#     (sets the RDP password, joins Tailscale) that hands off to...
#   - Setup.ps1 (committed, on the payload CD, non-secret): installs the CP agent, Python/Playwright,
#     copies the demo payload to C:\CheckPointDemo\, and registers (does NOT auto-run) the scheduled
#     task the SE triggers live.

locals {
  payload_iso_path = "${path.module}/build/${var.vm_name}-payload.iso"

  # Rebuild the payload ISO whenever any committed payload file, the CP installer, or its
  # install config changes.
  payload_files = fileset("${path.module}/payload", "**")
  payload_hash = sha1(join("", [
    for f in local.payload_files : filesha1("${path.module}/payload/${f}")
  ]))
}

# OPTIONAL pre-authorised tag:demo bootstrap key - only created when var.tailscale_enabled = true
# (default false, so the demo needs no tailnet at all; see variables.tf).
#
# reusable = true, NOT single-use: this VM is CATTLE, rebuilt per POV via `tofu apply -replace=...`,
# and a single-use key is consumed by the first clone - so a rebuild's clone would get an already-used
# key and sit unauthenticated ("needs to sign in"). A reusable key authenticates every rebuild. Scoped
# to tag:demo with a short expiry; recreate_if_invalid mints a fresh one once it expires. Disable node
# key expiry for tag:demo in your Tailscale admin console so a joined VM stays online.
resource "tailscale_tailnet_key" "demo" {
  count = var.tailscale_enabled ? 1 : 0

  reusable            = true
  ephemeral           = false
  preauthorized       = true
  expiry              = 3600
  description         = "${var.vm_name} bootstrap"
  tags                = ["tag:demo"]
  recreate_if_invalid = "always"
}

# Build the demo payload ISO locally (runs inside the toolbox — genisoimage is in tools/Dockerfile).
resource "null_resource" "payload_iso" {
  triggers = {
    payload_hash   = local.payload_hash
    cp_installer   = var.cp_installer_filename
    cp_silent_args = var.cp_installer_silent_args
    cp_create_msi  = tostring(var.cp_installer_create_msi)
    cp_file_hash   = try(filesha1("${path.module}/files/${var.cp_installer_filename}"), "")
    script_hash    = filesha1("${path.module}/scripts/build-payload-iso.sh")
  }

  provisioner "local-exec" {
    command = "bash '${path.module}/scripts/build-payload-iso.sh' '${path.module}' '${local.payload_iso_path}' '${var.cp_installer_filename}' '${var.cp_installer_silent_args}' '${tostring(var.cp_installer_create_msi)}'"
  }
}

# Upload the built payload ISO to the node's ISO datastore.
resource "proxmox_virtual_environment_file" "payload_iso" {
  content_type = "iso"
  datastore_id = var.iso_datastore_id
  node_name    = var.proxmox_node

  source_file {
    path      = local.payload_iso_path
    file_name = "${var.vm_name}-payload.iso"
  }

  depends_on = [null_resource.payload_iso]
}

# Cloudbase-Init userdata (secret-bearing; see templates/cloudbase-userdata.ps1.tftpl).
resource "proxmox_virtual_environment_file" "cloud_init" {
  content_type = "snippets"
  datastore_id = var.snippets_datastore_id
  node_name    = var.proxmox_node

  source_raw {
    data = templatefile("${path.module}/templates/cloudbase-userdata.ps1.tftpl", {
      admin_username = var.windows_admin_username
      admin_password = var.windows_admin_password
      # Empty when tailscale_enabled = false; the userdata then skips the Tailscale step entirely.
      ts_authkey  = var.tailscale_enabled ? tailscale_tailnet_key.demo[0].key : ""
      ts_hostname = var.vm_name
      # Optional browser-RDP tunnel token. Empty when cloudflare_enabled = false, in which case the
      # first-boot script logs that and skips the cloudflared install.
      cf_tunnel_token = var.cloudflare_enabled ? data.cloudflare_zero_trust_tunnel_cloudflared_token.vm[0].token : ""
    })
    file_name = "${var.vm_name}-userdata.ps1"
  }
}

resource "proxmox_virtual_environment_vm" "demo" {
  name        = var.vm_name
  description = "Check Point Workforce AI Security POV demo (ADR-I023). Windows 11, cloned from template ${var.template_vm_id}. Reach over Tailscale (RDP), tag:demo."
  node_name   = var.proxmox_node
  vm_id       = var.vm_id
  tags        = sort(["demo", "windows", var.environment])

  clone {
    vm_id = var.template_vm_id
    full  = true
  }

  # Windows 11 shape — these mirror the golden template (which already carries them). Declared
  # explicitly so a clone can't silently drift off the Win11-required hardware. VALIDATION POINT:
  # if bpg errors that the efi/tpm disk "already exists" on clone, drop these two blocks and let
  # them inherit from the template instead (see stack README).
  bios    = "ovmf"
  machine = "q35"

  efi_disk {
    datastore_id      = var.root_datastore_id
    type              = "4m"
    pre_enrolled_keys = true
  }

  tpm_state {
    datastore_id = var.root_datastore_id
    version      = "v2.0"
  }

  cpu {
    # host passthrough — required so the guest keeps passing Win11's CPU check (same as the template
    # and 41/43). This VM won't live-migrate across heterogeneous hosts — fine for a pinned demo VM.
    cores = var.vcpus
    type  = "host"
  }

  memory {
    dedicated = var.memory_mb
  }

  disk {
    datastore_id = var.root_datastore_id
    interface    = "virtio0"
    size         = var.root_disk_size_gb
    file_format  = "raw"
    discard      = "on"
  }

  network_device {
    bridge = "vmbr0"
    model  = "virtio"
  }

  # Demo payload as a data CD. SATA (AHCI) — natively supported by Windows, no virtio driver needed;
  # the cloud-init drive takes ide2, so this avoids that slot. Setup.ps1 finds it by volume label.
  cdrom {
    file_id   = proxmox_virtual_environment_file.payload_iso.id
    interface = "sata0"
  }

  agent {
    enabled = true
  }

  operating_system {
    type = "win11"
  }

  initialization {
    datastore_id      = var.root_datastore_id
    interface         = "ide2"
    user_data_file_id = proxmox_virtual_environment_file.cloud_init.id

    ip_config {
      ipv4 {
        address = "dhcp"
      }
    }
  }

  # Cloudbase-Init is one-shot on first boot; userdata/template edits must not silently recreate the
  # VM. efi_disk/tpm_state are set once at clone time and inherited thereafter.
  lifecycle {
    ignore_changes = [
      initialization,
      clone[0].vm_id,
      efi_disk,
      tpm_state,
    ]
  }
}
