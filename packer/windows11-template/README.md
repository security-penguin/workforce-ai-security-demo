# Windows 11 Pro golden template (Packer) — `packer/windows11-template`

Builds a sysprep'd, generalized **Proxmox template** (VM `9100` on **your Proxmox node**) that
the [`stack/`](../../stack) OpenTofu config
clones into a fresh Windows 11 VM per Check Point Workforce-AI-Security POV.

Decision record: **[ADR-I023](../../docs/ADR-I023-workforce-ai-security-demo-windows-vm.md)**.
Bring-up procedure (build → per-POV apply → live demo → rebuild):
**[runbook 16](../../docs/16-workforce-ai-security-demo-bringup.md)**.

A Windows 11 unattended install — TPM/Secure Boot, virtio driver injection during partitioning,
Cloudbase-Init, sysprep — is exactly what Packer's `proxmox-iso` builder is for. See ADR-I023 for the
Packer-vs-hand-built decision.

> ### Status: validated end-to-end
> This config has been built and validated against a real Proxmox cluster — the template builds, and
> clones boot, get an IP, run Cloudbase-Init, install the Check Point agent + demo payload, and accept
> RDP. A Windows 11 unattended install is still fiddly and **environment-specific**: you must stage
> your own ISOs, and the two things most likely to need tuning for your hardware are the **virtio
> driver letter in WinPE** and the **boot-from-CD keypress timing**. Work the
> **[live-validation checklist](#live-validation-checklist)** on your first build.

## How it runs — the toolbox, via `make` (ADR-I023)

Like `tofu plan/apply`, this build runs inside the **pinned toolbox** (`tools/Dockerfile`, which now
carries Packer) and is driven by `make`, with secrets injected by `op run`:

```sh
make op-win-template-build      # op run -> toolbox -> packer init + validate + build
```

It talks to the **real Proxmox API**, boots a VM, and drives Windows Setup, so it is operator-run from
a machine that can reach Proxmox — **never a CI gate**. `make op-win-template-build`
needs no secret beyond what `make op-apply` already uses — it derives Packer's token from
`PROXMOX_VE_API_TOKEN` and auto-generates a throwaway build-only WinRM password (invalidated by
sysprep). If the toolbox can't resolve the node's `*.ts.net` API FQDN, add MagicDNS:
`make op-win-template-build DOCKER_FLAGS="-it --dns 100.100.100.100"`.

## Prerequisites

1. **Proxmox reachability.** The toolbox must reach your node's API (e.g.
   `YOUR-NODE.YOUR-TAILNET.ts.net:8006` if you front it with Tailscale, or its LAN address). The build
   node needs **OVMF + swtpm** present, a **CPU on Windows 11's supported list** (the VM uses
   `cpu.type=host`, so the guest sees the real CPU and Setup gates on it), and ~100 GB free.
2. **`make op-win-template-build`** handles Packer + secrets. `packer init` (run by the target)
   fetches the `hashicorp/proxmox` and `rgl/windows-update` plugins. Running it by hand instead
   (`make op-shell`, then `cd packer/windows11-template && packer build .`) works too — just export
   `PKR_VAR_proxmox_token_secret` + `PKR_VAR_admin_password` yourself first.
3. **The two ISOs staged on your Proxmox node's `local` datastore** (see below). The **Cloudbase-Init MSI is NOT
   staged** — the build VM downloads it itself (below).

### ISOs

Both ISOs live in `/var/lib/vz/template/iso/` on your Proxmox node (the `local` datastore). Neither is committed.

- **Windows 11 ISO — the standard free download.** Get the official **multi-edition** ISO from
  Microsoft (microsoft.com/software-download/windows11 → "Download Windows 11 Disk Image (ISO) for
  x64 devices"; browse from macOS/Linux, or spoof the UA, to get the direct-ISO option). **No
  volume/Enterprise/special media and no product key are needed** — this template picks **Windows 11
  Pro** out of that multi-edition image with Microsoft's public generic Pro key and **deferred
  activation** (per the operator decision; a light unactivated watermark is acceptable for the lab).
  The operator downloads + stages it — this repo never fetches or commits it (~6 GB copyrighted
  media). `dism /Get-WimInfo /WimFile:<mount>\sources\install.wim` and confirm an image named exactly
  `Windows 11 Pro` (that string is `/IMAGE/NAME` in the answer file). Microsoft publishes no stable
  checksum, so compute your own and put it in the pkrvars:
  ```sh
  sha256sum Win11_24H2_English_x64.iso   # -> windows_iso_checksum = "sha256:<hex>"
  ```
- **virtio-win ISO — free, from the Fedora project.** Pinned to **`virtio-win-0.1.271`** in the
  `.example`. Download it in a browser from
  `https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/archive-virtio/`
  (the direct-download host is behind a bot-wall that blocks scripted `curl`/`wget`, so fetch it
  interactively), verify against the project's published `CHECKSUM`, then stage + record:
  ```sh
  sha256sum virtio-win-0.1.271.iso       # -> virtio_iso_checksum = "sha256:<hex>"
  ```
- **Cloudbase-Init MSI — you do NOT stage this anywhere.** Unlike the two ISOs, the MSI is
  **downloaded by the build VM itself** during provisioning (it has DHCP egress on `vmbr0`), from
  `cloudbase_init_msi_url`, and verified against `cloudbase_init_msi_sha256`. You only pin its hash:
  ```sh
  curl -fsSL https://www.cloudbase.it/downloads/CloudbaseInitSetup_1_1_4_x64.msi -o cb.msi
  sha256sum cb.msi                       # -> cloudbase_init_msi_sha256 = "<hex>"
  ```
  The install refuses to proceed on mismatch; leaving the hash blank installs with a warning (fine
  for first bring-up, pin it for the real template).

Stage the two ISOs with the Proxmox UI (Datastore `local` → ISO Images → Upload) or:
```sh
scp Win11_24H2_English_x64.iso virtio-win-0.1.271.iso root@10.0.0.10:/var/lib/vz/template/iso/
```

## Build

```sh
cp windows11.auto.pkrvars.hcl.example windows11.auto.pkrvars.hcl
# fill windows_iso_checksum, virtio_iso_checksum, cloudbase_init_msi_sha256 (+ adjust ISO filenames)

make op-win-template-build     # from the repo root: op run -> toolbox -> packer init/validate/build
# (or: make op-shell, then `cd packer/windows11-template && packer init . && packer validate . && packer build .`)
```

Expected wall-clock once the answer file is right: **~25–45 min** (Windows Setup + first boot +
Cloudbase-Init + sysprep; add 20–60 min if you enable the optional `windows-update` provisioner for
a release build). Packer destroys and recreates VM `9100` on every run, so the same ID doubles as
the scratch ID during iteration — no separate scratch VM needed.

## Live-validation checklist

Work these in order against a **real build** — they are the parts that cannot be verified by reading:

1. **virtio disk visible in WinPE.** If Setup reports "we couldn't find any drives," the viostor
   `DriverPaths` letter in `answer_files/autounattend.pkrtpl.xml` is wrong. Watch the Proxmox
   console; the virtio ISO is usually `E:` or `F:` in WinPE. Prune the D:/E:/F: candidates to the
   real one.
2. **Boot-from-CD prompt.** If the VM drops to the UEFI shell instead of Setup, tune `boot_wait` /
   `boot_command` in `windows11.pkr.hcl` (the "Press any key to boot from CD" keypress timing).
3. **Edition match.** If Setup errors on the image, `/IMAGE/NAME` doesn't match your ISO — fix the
   `<Value>` in the answer file to the exact `dism` name.
4. **WinRM handshake.** If Packer hangs at "Waiting for WinRM," the FirstLogonCommands didn't open
   WinRM — check the network-profile-to-Private step and the firewall rule via the console.
5. **Cloudbase-Init on the clone.** After the template exists, clone it (via the tofu stack) and
   confirm on first boot: it gets a DHCP IP, joins Tailscale, the local admin password is the
   tofu-supplied one (NOT the build password — see ADR-I023 security notes), and
   `C:\Program Files\Cloudbase Solutions\Cloudbase-Init\log\cloudbase-init.log` shows the userdata
   (Setup.ps1) ran.

## Files

| File | Purpose |
|---|---|
| `windows11.pkr.hcl` | `proxmox-iso` source (UEFI/TPM/q35/host-CPU/virtio) + build (guest agent → Cloudbase-Init → sysprep) |
| `variables.pkr.hcl` | inputs; secrets are `PKR_VAR_*` env-only |
| `windows11.auto.pkrvars.hcl.example` | pinned non-secret answers to copy + fill |
| `answer_files/autounattend.pkrtpl.xml` | unattended-install **template** — admin password rendered at build (never committed) |
| `scripts/install-qemu-guest-agent.ps1` | guest agent from the virtio ISO |
| `scripts/install-cloudbase-init.ps1` | Cloudbase-Init install + config (runs the per-POV Setup.ps1 on clone boot) |
| `scripts/sysprep.ps1` | `sysprep /generalize /oobe /shutdown` → template |

## Rebuilding the template later

Public AI sites and Windows both drift. To refresh the golden template: re-stage a current Windows
ISO + virtio ISO (bump versions/checksums in the pkrvars), then `packer build .` again — it replaces
VM `9100` in place. Existing per-POV clones are unaffected until you re-apply the tofu stack.
