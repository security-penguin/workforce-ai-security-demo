# Windows 11 Pro golden-template build for the on-prem Proxmox cluster (ADR-I023).
#
# Produces a sysprep'd, generalized Proxmox TEMPLATE (VM 9100 on pve3) that
# tofu/stacks/44-workforce-ai-security-demo clones per POV. This is the Windows analogue of
# ansible/roles/pve_template (which builds the Ubuntu cloud-init template) — there is no Ansible
# Windows-template equivalent, and a Windows unattended install (TPM/Secure Boot, virtio driver
# injection during partitioning, Cloudbase-Init, sysprep) is exactly what Packer's proxmox-iso
# builder exists to orchestrate. See ADR-I023 for the Packer-vs-hand-built decision.
#
# THIS BUILD IS NOT credential-free and does NOT run in the CI toolbox — it talks to the real
# Proxmox API, boots a VM, and drives Windows Setup. Run it from a tailnet-joined operator machine
# (the devcontainer, see .devcontainer/ + README) with the two PKR_VAR_* secrets sourced from
# 1Password. See README.md for the end-to-end procedure and the live-validation checklist.

packer {
  required_plugins {
    proxmox = {
      source  = "github.com/hashicorp/proxmox"
      version = "~> 1.2"
    }
    windows-update = {
      source  = "github.com/rgl/windows-update"
      version = "~> 0.16"
    }
  }
}

source "proxmox-iso" "windows11" {
  # ── Connection ──────────────────────────────────────────────────────────────
  proxmox_url              = var.proxmox_url
  insecure_skip_tls_verify = var.proxmox_insecure
  username                 = var.proxmox_token_id
  token                    = var.proxmox_token_secret
  node                     = var.proxmox_node

  # ── Template identity ───────────────────────────────────────────────────────
  vm_id                = var.template_vm_id
  vm_name              = var.template_name
  template_name        = var.template_name
  template_description  = var.template_description

  # ── Windows 11 hardware requirements (ADR-I023) ─────────────────────────────
  bios     = "ovmf" # UEFI — required for Secure Boot + Win11
  machine  = var.machine
  cpu_type = var.cpu_type
  cores    = var.cores
  sockets  = var.sockets
  memory   = var.memory
  os       = "win11"
  qemu_agent = true # the guest agent is installed by a provisioner below

  efi_config {
    efi_storage_pool  = var.efi_storage_pool
    efi_type          = "4m"
    pre_enrolled_keys = true # Secure Boot with Microsoft keys pre-enrolled
  }

  tpm_config {
    tpm_storage_pool = var.tpm_storage_pool
    tpm_version      = "v2.0"
  }

  # ── OS disk: virtio-blk (viostor) — matches the demo VM's virtio0 shape ─────
  # Windows Setup CANNOT see this disk until the viostor driver is injected in WinPE; that
  # injection is done by the DriverPaths in autounattend.pkrtpl.xml, pointing at the virtio ISO
  # attached below. This is THE fiddly part to validate live (README checklist item 1).
  scsi_controller = "virtio-scsi-single"
  disks {
    type         = "virtio"
    disk_size    = var.disk_size
    storage_pool = var.os_storage_pool
    format       = "raw"
    cache_mode   = "none"
    io_thread    = true
  }

  network_adapters {
    model  = "virtio"
    bridge = var.bridge
  }

  # ── Boot media ──────────────────────────────────────────────────────────────
  # The Windows 11 install ISO (operator-supplied, staged on `local`).
  boot_iso {
    type         = "ide"
    iso_file     = var.windows_iso_file
    iso_checksum = var.windows_iso_checksum
    unmount      = true
  }

  # virtio-win drivers — referenced by autounattend's DriverPaths during WinPE.
  additional_iso_files {
    type         = "ide"
    index        = 1
    iso_file     = var.virtio_iso_file
    iso_checksum = var.virtio_iso_checksum
    unmount      = true
  }

  # The answer file + provisioning scripts, built into a small ISO ON THE FLY from rendered
  # CONTENT — so the build-time admin password (var.admin_password) is templated in at build
  # time and NEVER committed to git. Windows Setup auto-detects autounattend.xml on any attached
  # volume root.
  additional_iso_files {
    type             = "ide"
    index            = 2
    iso_storage_pool = var.iso_storage_pool
    unmount          = true
    cd_label         = "PROVISION"
    cd_content = {
      "autounattend.xml" = templatefile("${path.root}/answer_files/autounattend.pkrtpl.xml", {
        admin_username = var.admin_username
        admin_password = var.admin_password
      })
    }
  }

  # ── Boot: install ISO FIRST, then dismiss the UEFI "Press any key to boot from CD" prompt ──
  # The plugin's default boot order puts the (empty) OS disk first (order=virtio0;ide0;net0), so the
  # keypress window shifts and Setup never boots. Force the Windows install CD (ide0 = boot_iso)
  # ahead of the disk. After Setup installs Windows and reboots, "press any key" appears again but no
  # key is sent, so it falls through to virtio0 and boots the installed OS — the normal pattern.
  boot = "order=ide0;virtio0;net0"
  # OVMF shows "Press any key to boot from CD or DVD" for only a few seconds; exact timing varies, so
  # send the key REPEATEDLY across the window rather than once. README checklist item 2.
  boot_wait    = "3s"
  boot_command = ["<spacebar><wait2><spacebar><wait2><spacebar><wait2><spacebar><wait2><spacebar>"]

  # ── Communicator: WinRM (enabled by autounattend's FirstLogonCommands) ──────
  communicator   = "winrm"
  winrm_username = var.admin_username
  winrm_password = var.admin_password
  winrm_timeout  = var.winrm_timeout
  winrm_use_ssl  = false
  winrm_insecure = true

  # Give Windows Setup + first boot time before Packer starts polling WinRM.
  task_timeout = "20m"
}

build {
  name    = "windows11-template"
  sources = ["source.proxmox-iso.windows11"]

  # NOTE: the QEMU guest agent is installed by the autounattend's FirstLogonCommands, NOT here — the
  # proxmox plugin needs the agent running to discover the VM's IP for WinRM, which happens before any
  # provisioner runs. Installing it as a provisioner would be too late (chicken-and-egg).

  # 1. Cloudbase-Init — the Windows cloud-init that runs the per-POV Setup.ps1 userdata the tofu
  #    stack passes in (ADR-I023: Cloudbase-Init stands in for Ansible on Windows).
  provisioner "powershell" {
    environment_vars = [
      "CLOUDBASE_INIT_MSI_URL=${var.cloudbase_init_msi_url}",
      "CLOUDBASE_INIT_MSI_SHA256=${var.cloudbase_init_msi_sha256}",
      "CLOUDBASE_INIT_USERNAME=${var.admin_username}",
    ]
    script = "${path.root}/scripts/install-cloudbase-init.ps1"
  }

  # 2. Windows Update — OPTIONAL and slow; disabled by default for fast iteration. Enable for the
  #    final "release" template so the demo VM isn't visibly patching in front of a customer.
  #    Uncomment to include (adds 20-60+ min):
  # provisioner "windows-update" {}

  # 3. Generalize + shut down. Runs LAST. Cloudbase-Init is configured (step 1) to run on the
  #    clone's first boot; sysprep /generalize /oobe /shutdown leaves the disk in the
  #    ready-to-clone state, and the proxmox-iso builder converts the stopped VM to a template.
  provisioner "powershell" {
    script = "${path.root}/scripts/sysprep.ps1"
    # sysprep shuts the VM down itself; expect WinRM to drop — don't treat that as an error.
    valid_exit_codes = [0, 1, 2300218, 3010]
  }
}
