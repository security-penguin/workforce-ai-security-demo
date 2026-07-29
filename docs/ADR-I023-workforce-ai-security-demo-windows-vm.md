# ADR-I023 — Check Point Workforce AI Security POV: a Windows 11 demo VM, Packer-built + tofu-cloned

**Status:** Accepted
**Date:** 2026-07-22

---

> **Provenance.** These decision records were written inside a larger private infrastructure estate
> and extracted with the demo. References to other `ADR-I0xx` records (e.g. ADR-I002 for the
> "public edge = Cloudflare, private plane = Tailscale" split, ADR-I005 for encrypted state, ADR-I007
> for on-prem Proxmox hosting) and to estate-only paths (`ansible/roles/…`, other `tofu/stacks/…`)
> point at things in **that** estate and are **not included here** — they are kept because they
> explain *why* this design looks the way it does. Everything you need to run the demo is in this repo.


## Context

Check Point sells a **Workforce AI Security** agent that watches what employees paste into public
AI chat sites (ChatGPT, Claude.ai, Gemini, Copilot) and flags/blocks sensitive data leaving the
org. We need to **demo this live to customers in a POV**: a real Windows desktop, the Check Point
agent installed, and a browser driving a scripted mix of sensitive and benign prompts against those
sites so the customer watches the agent react in Check Point's own console. After the POV we tear
the VM down and rebuild it identically for the next customer — cattle, not a pet.

Constraints and precedents already in the estate:

- **Hosting is on-prem Proxmox** (ADR-I007), not a new cloud provider — the same 3-node cluster the
  Check Point management stack (`41-onprem-checkpoint`, ADR-I018), the SOC router (`42-soc-router`),
  and the Lakera Guard demo VM (`43-lakera-guard-demo`, ADR-I020) already run on. `43-lakera-guard-demo`
  is the direct structural precedent: a **standalone Proxmox demo VM as its own tofu stack**, joined
  to the tailnet via a tofu-managed `tailscale_tailnet_key` scoped to `tag:demo`, reachable by
  operators over Tailscale only (ADR-I002) with no public inbound.
- **`cpu.type = "host"`** is the established pattern for pinned appliance/demo VMs (ADR-I018 for the
  Check Point appliance, ADR-I020 for Lakera, ADR-I021 for the k3s nodes). It is also a hard
  **requirement** here for a different reason: Windows 11's Setup gates on a supported CPU, and only
  full host passthrough presents one. your Proxmox node (`YOUR-NODE`) is an OptiPlex 7070 / **i7-9700**
  (9th-gen) — confirmed on Microsoft's Windows 11 supported-CPU list, with OVMF + swtpm present and
  ~1.8 TB free on `local-ssd`.
- **Every other VM in the estate is Linux**, provisioned as a clone of a shared cloud-init template.
  The Ubuntu template is built by `ansible/roles/pve_template`. **There is no Windows template and no
  Ansible path to build one.** Windows 11 additionally demands things no Linux VM here needs:
  UEFI + **Secure Boot** (`efi_disk`, pre-enrolled keys), a **TPM 2.0** (`tpm_state`), and — because
  the OS disk is virtio — **virtio driver injection during Setup's partitioning phase**, without
  which Windows Setup cannot see the disk at all.

Two decisions had to be made: **how to build the Windows golden image**, and **what plays the
cloud-init/Ansible role on Windows** for per-POV first-boot configuration.

## Decision

**Build a Windows 11 Pro golden Proxmox template with Packer (`packer/windows11-template`,
`proxmox-iso` builder), and clone it per POV from a standalone tofu stack
(`the stack/ directory`) — the same VM-shell-per-demo shape as
`43-lakera-guard-demo`, with Cloudbase-Init standing in for cloud-init/Ansible on the Windows side.**

- **Packer, not a hand-built template.** A Windows 11 unattended install has many fiddly,
  order-dependent steps — inject virtio drivers into WinPE so the disk is visible, wipe + lay out a
  UEFI partition table (ESP/MSR/Windows), install the Pro edition, skip every OOBE/Microsoft-account
  screen, install Cloudbase-Init + the QEMU guest agent, then `sysprep /generalize /oobe /shutdown`.
  Doing that by hand is unrepeatable and undocumented; Packer's `proxmox-iso` builder codifies the
  whole sequence and ends by converting the result to a Proxmox template, exactly mirroring what
  `ansible/roles/pve_template` does for Linux. The Packer config is committed and version-pinned; the
  ISOs and secrets are not. **The build runs through the same pinned toolbox as every other operation in this
  repo** - Packer ships in `tools/Dockerfile` and is driven by `make op-win-template-build` (secrets
  injected by `op run`, same as `make op-apply`). It talks to the live Proxmox API and drives Windows Setup, so like
  `tofu plan/apply` it is operator-run from a machine that can reach Proxmox, **never a CI gate**.

- **Windows 11 hardware shape, explicitly.** `bios = ovmf` + `efi_config { pre_enrolled_keys }`
  (Secure Boot), `tpm_config { tpm_version = "v2.0" }`, `machine = q35`, `cpu_type = host`. All four
  are required by Win11 Setup; all four are available on your Proxmox node (verified live).

- **Windows 11 Pro, generic key, deferred activation.** The template embeds Microsoft's *public*
  generic Pro key — enough to select the Pro edition and get Setup past the key prompt — and does
  **not** activate — so **no product key is needed** and the media is just the STANDARD free
  multi-edition Windows 11 ISO Microsoft distributes (no volume/Enterprise/special ISO). The operator
  downloads and stages it; it is never committed (it's large, copyrighted media, not a secret). The
  tradeoff (a faint unactivated watermark) was accepted for a lab/demo VM whose star is the Check
  Point console, not the desktop chrome.

- **Cloudbase-Init in place of Ansible for first-boot config (the Windows analogue of the
  ADR-I007 split).** The Linux demo VMs split provisioning as: tofu owns the VM shell + a *minimal*
  cloud-init (hostname, SSH key, Tailscale join), Ansible owns idempotent app config. Windows has no
  Ansible role here and the app config is a one-shot bootstrap, so **Cloudbase-Init's `UserDataPlugin`
  runs a single plain-PowerShell userdata script (`Setup.ps1`) on the clone's first boot** — it
  installs the Check Point agent, Python/Playwright + a browser channel, drops the demo payload, and
  registers (but does not auto-run) the scheduled task the SE triggers live. This is the pragmatic
  Windows equivalent of the cloud-init half of the split; there is no idempotent-Ansible half because
  the VM is disposable (rebuilt per POV). Cloudbase-Init is installed and configured **once, into the
  template**, so every clone inherits it.

- **Installer + secrets stay out of git.** The Check Point agent installer is operator-dropped per
  POV into a gitignored `files/` dir (it is licensed and customer-specific). The build-time WinRM
  admin password is rendered into the answer file at build time from `PKR_VAR_admin_password` (never
  committed) and is **build-scope only**: `sysprep /generalize` plus the clone's Cloudbase-Init
  password reset from tofu-supplied cloud-init metadata mean the build password never reaches a POV
  VM. The per-POV local-admin password and the Tailscale OAuth creds are sensitive, env-only tofu
  variables, matching every other stack.

- **Two units.** The Packer golden template (`packer/windows11-template`) and the per-POV tofu stack
  (`stack/`) are independent: they are coupled only by the template VM ID (`9100`). Build the template
  once, then clone from it per POV.

## Consequences

**Positive:** the golden image is reproducible and documented instead of a hand-clicked pet —
rebuildable when Windows or the AI sites drift. Reuses the proven `43-lakera-guard-demo` shape
(standalone stack, `tag:demo` tailnet key, tailnet-only RDP, cattle-not-pets rebuild) so the demo
fits the estate's existing operational model. No secrets, product keys, or vendor media (the Windows
ISO, the Check Point installer) enter git. The demo VM is
reachable only over the tailnet — no public inbound, consistent with ADR-I002.

**Negative / risks:** a Windows 11 unattended install is genuinely fiddly and **the Packer config is
worthless until validated end-to-end against the real cluster** — virtio-driver drive-letter
assignment in WinPE, the boot-from-CD keypress timing, the exact edition name in the ISO, and the
Cloudbase-Init metadata-service class are all things that can only be confirmed by building (see the
README live-validation checklist; the template is not "golden" until a clone boots, gets an IP, runs
Cloudbase-Init, and accepts RDP). This VM won't live-migrate (`cpu.type = host`) — the same accepted
tradeoff as the Check Point and Lakera VMs, and here also a Win11 requirement. Packer is now one more
pinned tool in the toolbox (`tools/Dockerfile`, sha256-verified like the rest) rather than a separate
image — one toolchain to maintain, `make op-win-template-build` alongside `make op-apply`. Driving real third-party AI sites
with Playwright is inherently brittle (their DOM changes under us) and is a per-POV maintenance cost,
addressed by isolating each site's selectors — see the payload README, not this ADR.

## Related

- ADR-I020 (Lakera Guard demo Proxmox VM — the standalone-demo-VM / `tag:demo` structural precedent)
- ADR-I018 (Check Point on-prem management VM — the `cpu.type = "host"` precedent, and the product
  family this demo shows off)
- ADR-I007 (Proxmox virtualisation layer — the cloud-init/Ansible ownership split this ADR ports to
  Cloudbase-Init on Windows)
- ADR-I002 (Tailscale private plane — operators reach the demo VM over the tailnet only, no public
  inbound)
- ADR-I021 (k3s `cpu.type = host` — the passthrough/no-live-migration tradeoff)
- `packer/windows11-template/README.md` (build procedure + live-validation checklist)
- `docs/16-workforce-ai-security-demo-bringup.md` (end-to-end bring-up)
