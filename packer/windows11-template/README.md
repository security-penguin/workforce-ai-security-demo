# Build the Windows 11 golden template

**You do this once.** It produces a reusable Proxmox **template** (VM `9100`). After that, the
[`stack/`](../../stack) OpenTofu config clones a fresh demo VM from it in a couple of minutes, as many
times as you like — that clone-per-POV loop is the thing you'll actually use day to day.

Packer drives a completely unattended Windows 11 install: it boots the ISO, injects the virtio storage
driver so Setup can see the disk, clicks through every OOBE screen, installs the QEMU guest agent and
Cloudbase-Init, then runs `sysprep /generalize` and converts the result into a template.

**Time:** ~25–45 min, mostly unattended. **You need:** a Proxmox node, two ISOs, and an API token.

---

## Step 1 — Check your Proxmox node can host Windows 11

Windows 11 Setup refuses to install without these, so confirm them first:

| Requirement | Why | How to check |
|---|---|---|
| **OVMF (UEFI) + swtpm** | Win11 needs UEFI + Secure Boot + TPM 2.0 | `pveversion` — both ship with Proxmox 7+; `swtpm` must be installed |
| **A Win11-supported CPU** | The VM uses `cpu_type = host`, so the guest sees your real CPU and Setup gates on it | check your CPU against Microsoft's supported-processor list |
| **~100 GB free** on a VM-image datastore | the template disk is 64 GB, plus the build VM | `pvesm status` |
| **API reachable** from where you run `make` | Packer talks to the Proxmox API | `curl -k https://YOUR-NODE:8006/api2/json/version` |

## Step 2 — Create a Proxmox API token

Proxmox UI → **Datacenter → Permissions → API Tokens → Add**. Give the user `PVEVMAdmin` on `/` (it
creates, configures and destroys VMs). Copy the token — you get the secret **once**.

Export it in the full form `user@realm!token-id=uuid`:

```sh
export PROXMOX_VE_API_TOKEN='tofu@pve!packer=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx'
```

The build splits this automatically into the token id and secret Packer needs — you don't set anything
else. (Or keep it in 1Password and use `make op-win-template-build`, see
[`secrets.op.env.example`](../../secrets.op.env.example).)

## Step 3 — Stage the two ISOs on the node

Both go in the node's `local` datastore (`/var/lib/vz/template/iso/`). Neither is committed here — one
is copyrighted media, the other is a third-party build.

**a) Windows 11** — the *standard free* multi-edition ISO. No volume licence, no Enterprise media and
**no product key**: the answer file selects **Windows 11 Pro** using Microsoft's public generic Pro key
and leaves activation deferred (a faint watermark on the desktop, irrelevant for a demo).

- Download: [microsoft.com/software-download/windows11](https://www.microsoft.com/software-download/windows11)
  → *"Download Windows 11 Disk Image (ISO) for x64 devices"*. Browse from macOS/Linux to get the direct
  ISO option (from Windows the page pushes the upgrade tool instead).
- Confirm the edition name matches the answer file, or Setup will error:
  ```sh
  # from a Windows box, or 7z/wiminfo on Linux
  dism /Get-WimInfo /WimFile:<mounted-iso>\sources\install.wim   # expect an image named exactly: Windows 11 Pro
  ```

**b) virtio-win** — free, from the Fedora project. Provides the storage driver Setup needs and the guest
agent.

- Download `virtio-win-0.1.285.iso` from the
  [`virtio-win-0.1.285-1` release](https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/archive-virtio/virtio-win-0.1.285-1/)
  **in a browser** — the host blocks scripted `curl`/`wget`. (Note the release *directory* carries the
  `-1` build suffix while the ISO inside does not.) Any later release works — update the filename and
  checksum in step 4 to match whatever you download.
- Verify it against the project's published `CHECKSUM` file.

**Upload both** via the Proxmox UI (*Datastore `local` → ISO Images → Upload*) or `scp` them to
`/var/lib/vz/template/iso/` on the node.

**Then record their checksums** — Packer verifies the ISOs before booting them:

```sh
sha256sum Win11_24H2_English_x64.iso virtio-win-0.1.285.iso
```

> **Cloudbase-Init needs no staging.** The build VM downloads that MSI itself over its own DHCP egress
> and verifies it against a hash you pin in step 4.

## Step 4 — Fill in your settings

```sh
cd packer/windows11-template
cp windows11.auto.pkrvars.hcl.example windows11.auto.pkrvars.hcl   # gitignored
```

Edit it and set:

| Setting | Value |
|---|---|
| `proxmox_url` | `https://YOUR-NODE:8006/api2/json` |
| `proxmox_node` | your node's name in the cluster (`pvecm nodes`) |
| `windows_iso_file` / `virtio_iso_file` | the filenames you uploaded, e.g. `local:iso/Win11_24H2_English_x64.iso` |
| `windows_iso_checksum` / `virtio_iso_checksum` | the `sha256:` values from step 3 |
| `cloudbase_init_msi_sha256` | see below |
| `os_/efi_/tpm_storage_pool` | a datastore that takes VM images (often `local-lvm`) |

For the Cloudbase-Init hash:

```sh
curl -fsSL https://www.cloudbase.it/downloads/CloudbaseInitSetup_1_1_4_x64.msi | sha256sum
```

*(Leaving it blank still installs, with a warning — fine for a first attempt, pin it for real use.)*

**Secrets are not in this file.** The Proxmox credentials come from `PROXMOX_VE_API_TOKEN` (step 2), and
the build-time Windows admin password is generated per run and thrown away — `sysprep` invalidates it,
and the per-POV password is set later by the tofu stack, so it never reaches a demo VM.

## Step 5 — Build

From the **repo root**:

```sh
make win-template-build          # or: make op-win-template-build  (secrets from 1Password)
```

It checks your token and pkrvars file are present, then runs `packer init`, `validate` and `build`.
Watch progress in the Proxmox console for VM `9100` — Setup runs itself.

Done when Packer prints `Build 'proxmox-iso.windows11' finished` and VM `9100` shows as a **template**
in Proxmox. Now go build a demo VM: [runbook 16](../../docs/16-workforce-ai-security-demo-bringup.md).

Re-running the build **replaces** VM `9100`, so it doubles as the scratch VM while you iterate — no
cleanup needed between attempts. Existing demo clones are unaffected.

---

## If the build fails

The install is environment-specific; these are the things that actually vary. Watch the Proxmox console
for VM `9100` — the failure is almost always visible on screen.

| Symptom | Cause | Fix |
|---|---|---|
| *"We couldn't find any drives"* | Setup can't see the virtio disk — the virtio ISO got a different drive letter in WinPE | In `answer_files/autounattend.pkrtpl.xml`, correct the viostor `DriverPaths` letter (usually `E:` or `F:`) |
| VM sits at the UEFI shell instead of Setup | the *"Press any key to boot from CD"* keypress was mistimed | Tune `boot_wait` / `boot_command` in `windows11.pkr.hcl` |
| Setup errors on the image | your ISO's edition name isn't `Windows 11 Pro` | Set the `/IMAGE/NAME` `<Value>` in the answer file to the exact `dism` name from step 3 |
| Packer hangs at *"Waiting for WinRM"* | WinRM never opened — the first-logon commands didn't run | Check the network-profile and firewall steps on the console |
| `401 Authentication failed` | token wrong or malformed | `PROXMOX_VE_API_TOKEN` must be the whole `user@realm!token-id=uuid`, and the user needs `PVEVMAdmin` |

**After the template exists**, verify a clone (via the tofu stack) actually boots correctly: it should
get a DHCP address, and
`C:\Program Files\Cloudbase Solutions\Cloudbase-Init\log\cloudbase-init.log` should show the first-boot
script ran. Its admin password should be the one *you* set in the stack — **not** the build password.

## Rebuilding later

Windows and the AI sites both drift. To refresh: download current ISOs, update the filenames and
checksums in your pkrvars, and run `make win-template-build` again.

## What's in here

| File | Purpose |
|---|---|
| `windows11.pkr.hcl` | the build definition — VM shape (UEFI/TPM/q35/host-CPU/virtio) and the provisioning order |
| `variables.pkr.hcl` | every input and its default |
| `windows11.auto.pkrvars.hcl.example` | copy to `windows11.auto.pkrvars.hcl` and fill in (step 4) |
| `answer_files/autounattend.pkrtpl.xml` | the unattended-install answer file (admin password injected at build time, never committed) |
| `scripts/install-qemu-guest-agent.ps1` | guest agent, from the virtio ISO |
| `scripts/install-cloudbase-init.ps1` | Cloudbase-Init — what runs the per-POV first-boot script on each clone |
| `scripts/sysprep.ps1` | generalises the image and shuts down, so it can become a template |

Background on why Packer + Cloudbase-Init: [ADR-I023](../../docs/ADR-I023-workforce-ai-security-demo-windows-vm.md).
