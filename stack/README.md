# 44-workforce-ai-security-demo — Check Point Workforce AI Security POV VM

Provisions the **VM shell + demo payload** for a Check Point Workforce AI Security POV: a Windows 11
desktop cloned from the golden template, with the Check Point agent, Playwright, and a config-driven
prompt set, so an SE can show the agent flagging sensitive prompts against public AI chat sites live
and rebuild the VM identically for the next customer.

Decision record: **[ADR-I023](../../../docs/adr/ADR-I023-workforce-ai-security-demo-windows-vm.md)**.
Bring-up: **[runbook 16](../../../docs/runbooks/16-workforce-ai-security-demo-bringup.md)**.
Golden template build: **[`packer/windows11-template`](../../../packer/windows11-template)** — build
that first; this stack clones its output (VM `9100`).

## What this stack owns vs. what runs on the VM

- **tofu (this stack):** the VM shell — clone template `9100` (UEFI+SecureBoot+TPM2.0, q35,
  `cpu.type=host`, virtio disk/NIC), a `tag:demo` Tailscale key, the **payload ISO** (built locally
  from the committed `payload/` + the operator's CP installer in `files/`), and a **secret-bearing
  Cloudbase-Init userdata** (`templates/cloudbase-userdata.ps1.tftpl`) that sets the RDP password,
  enables RDP, and joins Tailscale.
- **`Setup.ps1` (committed, on the payload CD, non-secret):** the app bootstrap the userdata hands
  off to — installs the CP agent, Python/Playwright/Chromium, copies the payload to
  `C:\CheckPointDemo\`, and registers (does NOT auto-run) the SE-triggered scheduled task.

This is the Windows form of the ADR-I007 split (tofu = one-shot VM shell; Cloudbase-Init = first-boot
config), the same division `43-lakera-guard-demo` uses with cloud-init + Ansible.

## Prerequisites

1. **The golden template exists.** `packer/windows11-template` has built VM `9100` on `pve3`. This
   stack cannot apply without it.
2. **Confirm node capacity.** `pve3` (YOUR-NODE) is the target — the Win11-capable node. A
   Windows VM is heavier than the Linux demo VMs; check free RAM/CPU (`pvesh get /nodes` or the UI)
   before apply.
3. **Drop the CP installer** into `files/` and set `cp_installer_filename` (+ `cp_installer_silent_args`
   for an EXE). See [`files/README.md`](files/README.md). Leave it empty to build without the agent.
4. **Standard stack env** (break-glass / 1Password —
   `op run --env-file=secrets.op.env -- make op-apply STACK=44-workforce-ai-security-demo`):
   `TF_VAR_state_passphrase`, `PROXMOX_VE_API_TOKEN`, `TAILSCALE_TAILNET`, the **tag:demo** OAuth
   client `TF_VAR_tailscale_oauth_client_id`/`_secret` (the SAME dedicated client `43` uses — NOT the
   shared client; see `versions.tf`), and **`TF_VAR_windows_admin_password`** (the per-POV RDP
   password, sensitive).

## Provisioning

```sh
make op-plan  STACK=44-workforce-ai-security-demo    # review the VM + payload ISO + userdata
make op-apply STACK=44-workforce-ai-security-demo
```

On first boot Cloudbase-Init runs the userdata → `Setup.ps1`. Then RDP to
`workforce-ai-security-demo.<tailnet_domain>` over the tailnet as the admin account and run the demo
(runbook 16 / [`payload/README.md`](payload/README.md)).

## Files

| File | Purpose |
|---|---|
| `versions.tf` | provider pins + `bpg/proxmox` / `tailscale` (dedicated tag:demo client) auth |
| `variables.tf` | inputs (node, sizing, template id, admin password, CP installer) |
| `main.tf` | the VM (clone) + `tag:demo` key + payload-ISO build/upload + Cloudbase-Init userdata |
| `templates/cloudbase-userdata.ps1.tftpl` | secret-bearing first-boot PowerShell (password, RDP, Tailscale) → hands off to Setup.ps1 |
| `scripts/build-payload-iso.sh` | assembles the payload ISO (genisoimage; runs in the toolbox) |
| `payload/` | committed Playwright project (`run_demo.py`, `prompts/prompt-library.yaml`, `Setup.ps1`) |
| `files/` | operator-dropped CP installer (gitignored) |
| `outputs.tf` / `shared.auto.tfvars` / `encryption.tf` / `backend.tf` | outputs / pinned answers / state encryption / backend |

## Rebuild (cattle, not a pet)

Between POVs, rebuild identically:

```sh
tofu apply -replace='proxmox_virtual_environment_vm.demo'
```

destroys + recreates the VM from template `9100` — Cloudbase-Init + `Setup.ps1` re-run, a fresh
`tag:demo` key is minted, and the payload ISO is rebuilt from the current `payload/` + `files/`. Swap
the CP installer or edit `payload/prompts/prompt-library.yaml` (e.g. the customer's placeholder
company) first. Same idiom as `43-lakera-guard-demo`'s Rebuild section.

## Validation status

⚠️ This stack **has not been applied** — it depends on the golden template, which is itself pending
live validation (see the Packer README checklist). The bpg clone-of-a-Win11-template specifics called
out in `main.tf` (efi/tpm on clone, the payload-CD interface, `ostype=win11`) are the things to
confirm on the first real apply.
