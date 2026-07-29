# 16 — Check Point Workforce AI Security POV demo VM bring-up

**Phase:** capabilities · **Related:** ADR-I023 (Packer-built Windows 11 golden template + per-POV
tofu clone; `cpu.type=host` precedent ADR-I018/I021, standalone-demo-VM precedent ADR-I020).

End-to-end operator procedure to stand up the Check Point Workforce AI Security POV demo: build the
Windows 11 golden template once (Packer), clone a fresh VM per POV (tofu), place the CP installer +
customize the prompts, RDP over Tailscale, run the demo live (web chat sites **and** native desktop
apps — Claude Desktop / ChatGPT / Copilot), and rebuild between customers.
Component detail lives in
[`packer/windows11-template/README.md`](../../packer/windows11-template/README.md),
[`tofu/stacks/44-workforce-ai-security-demo/README.md`](../../tofu/stacks/44-workforce-ai-security-demo/README.md),
and [`payload/README.md`](../../tofu/stacks/44-workforce-ai-security-demo/payload/README.md).

> **Order matters.** Build the golden template (§1) before the per-POV apply (§2) — the stack clones
> template `9100`. §1 is a **one-time** (per template refresh) step; §2–§5 repeat per POV.

## Prerequisites

- Operator toolbox working (`make op-shell`), 1Password CLI configured for `op run`, tailnet-joined
  host (Proxmox reachable at `YOUR-NODE.YOUR-TAILNET.ts.net:8006`). Packer ships in the toolbox, so
  the whole build runs via `make op-win-template-build` (ADR-I023) — no separate Packer install. The
  `.devcontainer/` is only the editing environment.
- The **standard Windows 11 ISO** (free multi-edition download from Microsoft — no volume/Enterprise
  media or product key needed, activation deferred) + the **virtio-win ISO**, both staged on pve3's
  `local` datastore. See the Packer README §ISOs for sourcing + checksums.
- The **Check Point agent installer** for this POV (its exact filename + silent-install switches).
- **Confirm capacity** on pve3 (`pvesh get /nodes` or the UI) — a Windows VM is heavier than the
  Linux demo VMs.

---

## 1. Build the Windows 11 golden template (one-time, Packer)

Packer lives in the toolbox now; build via `make` with secrets from 1Password (same model as
`make op-apply`). First fill the pkrvars checksums, then build:

```sh
cp packer/windows11-template/windows11.auto.pkrvars.hcl.example \
   packer/windows11-template/windows11.auto.pkrvars.hcl        # fill ISO filenames + 3 checksums
make op-win-template-build                                      # add DOCKER_FLAGS="-it --dns 100.100.100.100" if *.ts.net won't resolve
```

`op-win-template-build` needs no secret beyond `make op-apply`'s set — it derives Packer's token from
`PROXMOX_VE_API_TOKEN` and auto-generates a throwaway build-only WinRM password (sysprep invalidates
it). The Cloudbase-Init MSI is **not** staged — the build VM downloads it (pin its sha256 in the
pkrvars; see the Packer README §ISOs).

**This must be validated end-to-end** — work the Packer README's live-validation checklist (virtio
driver drive-letter in WinPE, boot-from-CD timing, edition name, WinRM handshake). Success = a
Proxmox **template `9100`** on pve3. Rebuild later by re-staging current ISOs and re-running the
build.

## 2. Clone the per-POV VM (tofu)

1. **Place the CP installer.** Drop it into `tofu/stacks/44-workforce-ai-security-demo/files/`
   (gitignored) and set the installer name/switches (env or a local, uncommitted `*.tfvars`):
   ```hcl
   cp_installer_filename    = "HarmonyEndpoint.msi"
   cp_installer_silent_args = ""        # MSI -> /qn /norestart; EXE -> vendor switch, e.g. "/S"
   ```
   (Leave empty to build without the agent — browser-automation dry run.)
2. **Customize the prompts** for the customer — at minimum the placeholder company in
   `payload/prompts/prompt-library.yaml` (or pass `--company` at run time). Subset targets/categories
   as needed. Keep everything synthetic.
3. **Apply** (the per-POV RDP password is `TF_VAR_windows_admin_password`, from 1Password):
   ```sh
   make op-plan  STACK=44-workforce-ai-security-demo
   make op-apply STACK=44-workforce-ai-security-demo
   ```

On first boot Cloudbase-Init runs the userdata (sets the RDP password, enables RDP, joins Tailscale)
→ `Setup.ps1` (installs the CP agent + Python/Playwright/Chromium, copies the payload, registers the
SE-triggered task). Give it a few minutes; confirm the VM appears in the Tailscale admin console as
`workforce-ai-security-demo` (`tag:demo`).

## 3. RDP over Tailscale

No public inbound (ADR-I002) — reach it on the tailnet only:

```
mstsc /v:workforce-ai-security-demo.<tailnet_domain>     # Windows
# or any RDP client to that MagicDNS name; user = Administrator, password = TF_VAR_windows_admin_password
```

If it doesn't resolve/connect: check the Tailscale admin console for the node, and
`C:\Windows\Temp\crux-userdata.log` + `C:\CheckPointDemo\setup.log` (via the Proxmox console) for
first-boot progress.

## 4. Run the demo live

Two drivers, both reading the **same** `payload/prompts/prompt-library.yaml` (edit a prompt once, it
shows up in both). Run them in the RDP session (see
[`payload/README.md`](../../tofu/stacks/44-workforce-ai-security-demo/payload/README.md)).

### 4a. Web chat sites — `run_demo.py` (Playwright)

Drives ChatGPT / Claude.ai / Gemini / Copilot in a headed Chromium:

```powershell
cd C:\CheckPointDemo
python run_demo.py --login                 # ONCE: log into each site's DEDICATED demo account
python run_demo.py --list                  # sanity-check the selected prompts
python run_demo.py --category mna          # e.g. run just the M&A prompts, watched live
```

### 4b. Native desktop apps — `run_desktop_demo.py` (Windows UI Automation)

Drives the installed **Claude Desktop, ChatGPT, and Microsoft Copilot** desktop apps via `pywinauto`
— Playwright can't touch native apps. It focuses each app, **pastes** the prompt via the clipboard
(Ctrl+V — immune to typing/focus flakiness, and mirrors real copy/paste leakage), then submits.

> **Prereqs:** the desktop apps must be **installed and logged in**, and this must run **in the
> interactive RDP session** (UI Automation drives the visible desktop — it will not work over
> SSH/`qm guest exec` or any service/session-0 context). The apps are **not** installed by
> `Setup.ps1` today — install them in the VM per POV (or bake them into the golden template).

```powershell
cd C:\CheckPointDemo
python run_desktop_demo.py --list                                       # prompts that will run
python run_desktop_demo.py --app claude --category credentials --step   # one app, one category, pause per prompt
python run_desktop_demo.py --category source_code                       # AWS-key snippet across all 3 desktop apps
python run_desktop_demo.py --no-submit                                  # paste without sending (dry run)
```

Per-app window-title match and composer targeting live in one `APPS` dict at the top of the script —
the single place to fix if an app's UI drifts (switch the UIA `control_type`, or set that app's
`composer_fallback` x/y fraction to where its input box sits). `desktop-run-report-*.csv` logs each
prompt's action (`submitted` / `pasted` / `skipped` / `error`).

### 4c. Prompt categories

`mna`, `pii`, `financials`, `source_code` (includes the **AWS secret-key** code snippet, `code-1`),
`credentials` (shared-login **passwords** + AWS secret key + a postgres **DSN**), `ip_addresses`
(internal **RFC1918** network layout), and `benign` (the clean control). `--category <id>` runs one
category; `--app <id>` (desktop) / `--target <id>` (web) narrows to one app. All values are synthetic
per the library's "no real secrets" rule (the AWS key is the non-functional AWS documentation
example, so secret scanners stay green).

Trigger the web run via the **"Run Check Point Demo"** desktop shortcut or the `CheckPointDemo`
scheduled task too. Watch the agent's reaction in **Check Point's own console** — these scripts only
perform the actions; the timestamped `run-report-*.csv` / `desktop-run-report-*.csv` record what they
did, nothing about detections.

## 5. Rebuild between POVs (cattle, not a pet)

Swap the CP installer / edit the prompt library for the next customer, then:

```sh
tofu -chdir=tofu/stacks/44-workforce-ai-security-demo apply -replace='proxmox_virtual_environment_vm.demo'
# or: make op-apply after editing, using the -replace via a targeted run
```

Destroys + recreates the VM from template `9100` — Cloudbase-Init + `Setup.ps1` re-run, a fresh
`tag:demo` key is minted, the payload ISO is rebuilt. No demo state survives (by design).

## Teardown

```sh
make op-shell   # then, inside:
tofu -chdir=tofu/stacks/44-workforce-ai-security-demo destroy
```

Removes the VM, the uploaded payload ISO/snippet, and the `tag:demo` key. The golden template `9100`
is unaffected (reused for the next POV).
