# Check Point Workforce AI Security — POV demo VM

A **repeatable Windows 11 demo VM** for a Check Point Workforce AI Security POV: the agent installed,
and scripted browser + native-desktop automation that pastes a library of **synthetic sensitive data**
into public AI chat sites so the customer watches the agent react in Check Point's own console.

Built as *cattle*: rebuild it identically between customers with one command.

> **The scripts only perform the actions.** Nothing here asserts what the agent detects — that is the
> point of the demo, shown live in Check Point's console.

## What you get

- **A per-POV Windows 11 VM on Proxmox**, cloned from a golden template (OpenTofu).
- **Automatic first-boot setup** — Check Point agent, Python/Playwright + Chromium, the demo payload,
  correct clock/timezone and RDP (plus Tailscale, if you opt in).
- **A prompt library** (`stack/payload/prompts/prompt-library.yaml`) of synthetic-but-format-valid
  sensitive data: passwords, API keys/secrets, AWS/Azure/GCP credentials, source code with secrets,
  Luhn-valid card PANs, PCI test data, bank accounts (incl. NZ) + IBAN, NZ IRD numbers, confidential
  business strategy, privileged legal text — plus a benign control set.
- **Two drivers**: `run_demo.py` (web chat sites, Playwright) and `run_desktop_demo.py` (native Claude
  Desktop / ChatGPT / Copilot apps, Windows UI Automation).
- **Optional browser-based RDP** for team members via Cloudflare Access — no tailnet, no client.

## Prerequisites

| Need | Notes |
|---|---|
| **Proxmox** node with OVMF + swtpm | Windows 11 requires UEFI + TPM 2.0 and a supported CPU, so the VM uses `cpu.type=host` — the node's CPU must be on Microsoft's Win11 list. |
| **Windows 11 + virtio-win ISOs** | Staged on the node, to build the golden template. |
| **Check Point agent installer** | Yours, per POV. Drop it in `stack/files/` (gitignored). |
| **Docker** + **1Password CLI** (`op`) | The toolbox runs in Docker; `op run` injects secrets. |
| Tailscale *(optional, **off by default**)* | Private operator RDP over your own tailnet. Not required — see **Reaching the VM** below. |
| Cloudflare zone + Zero Trust *(optional)* | Browser-based RDP for team members. |

## Quick start

```sh
# 1. Build the golden Windows 11 template ONCE (see packer/windows11-template/README.md)
#    -> produces a Proxmox template, default VM ID 9100

# 2. Configure
cp stack/shared.auto.tfvars.example stack/shared.auto.tfvars   # fill in your node/IDs
cp secrets.op.env.example secrets.op.env                       # point at your 1Password items
cp <your-installer>.exe stack/files/

# 3. Deploy
make validate      # credential-free syntax check
make op-plan
make op-apply

# 4. Between customers — rebuild identically
make op-rebuild
```

Then RDP in and run the demo (see [`docs/16-workforce-ai-security-demo-bringup.md`](docs/16-workforce-ai-security-demo-bringup.md)):

```powershell
cd C:\CheckPointDemo
python run_demo.py --login                       # once, log into each site's demo account
python run_demo.py --category credit_cards       # or nz_ird, cloud_credentials, legal_privileged, ...
python run_desktop_demo.py --app claude --category credentials --step
```

## Reaching the VM

The VM never exposes RDP publicly. Pick whichever suits you:

| Path | Setup | Notes |
|---|---|---|
| **Proxmox console** | none | Always available; fine for a quick look or first-boot debugging. |
| **Your LAN / existing VPN** | none | The VM takes a DHCP address on the bridge you point it at. |
| **Cloudflare Access browser-RDP** | a Cloudflare zone + Zero Trust (see the tfvars example) | Authenticated, rendered in the browser — nothing for a viewer to install. Best for sharing a live demo. |
| **Tailscale** *(optional, off by default)* | `tailscale_enabled = true` + an OAuth client scoped to `tag:demo` | Private operator RDP with no inbound ports. Only worth it if you already run a tailnet. |

**Tailscale is disabled by default** (`tailscale_enabled = false`): the wiring is all here, but the
demo needs no tailnet. Turn it on by setting that variable, supplying the two
`TF_VAR_tailscale_oauth_client_*` values, and allowing your identity → `tag:demo:3389` in your tailnet
ACL. With it off, no Tailscale resource is created and the first-boot script skips the step entirely.

## Customising for a customer

- `placeholder_company` in the prompt library substitutes `{company}` in every prompt.
- Add/remove categories and prompts; tag each with the target site(s).
- **Keep everything synthetic.** Never put real customer data, real PII, or live secrets in the library.

Some prompts store credential-shaped values **split** under a `parts:` map and the drivers re-join them
at run time — so secret scanners stay green on the repo while the AI chat still receives the full value.
Keep that convention for any new credential-like test data, and never put a *real* secret there.

## Running the tooling — two options

Every `make` target runs the same way whether you containerise or not.

### Option 1 — containerised (recommended, no host installs)

Build the toolbox once. It is self-contained and pins every tool with a sha256-verified download
(`tofu`, `packer`, `genisoimage`, `python3`+`pyyaml`, `shellcheck`, `gitleaks`, `openssh`):

```sh
make toolbox-build      # builds workforce-ai-security-demo-toolbox:local from tools/Dockerfile
make check              # then use any target normally
make op-apply
```

### Option 2 — your own local tools

If you already have the tools on `PATH`, add `LOCAL=1` to any target and Docker is skipped entirely:

```sh
make LOCAL=1 doctor     # what have I got / what is missing?
make LOCAL=1 check
make LOCAL=1 op-apply
```

You need: **tofu**, **genisoimage** (payload ISO), **python3 + pyyaml**, and **packer** only if you
build the golden template. `shellcheck`/`gitleaks` are optional (the checks skip them politely).

```sh
# macOS
brew install opentofu packer cdrtools shellcheck gitleaks && pip3 install pyyaml   # cdrtools provides mkisofs
# Debian/Ubuntu
sudo apt install genisoimage python3-yaml shellcheck   # tofu/packer: use their official repos
```

> On macOS `genisoimage` is provided as `mkisofs` by `cdrtools`; `stack/scripts/build-payload-iso.sh`
> accepts either. If neither is present, use Option 1.

`make doctor` (with or without `LOCAL=1`) prints exactly which tools resolve, so you can see what a
given path is missing before you run a deploy.

## Documentation

- [`docs/ADR-I023…`](docs/ADR-I023-workforce-ai-security-demo-windows-vm.md) — why a Packer golden template + per-POV tofu clone.
- [`docs/ADR-I024…`](docs/ADR-I024-web-rdp-cloudflare-access-demo-vm.md) — browser-based RDP via Cloudflare Access, **including the five corrections** that make it actually work.
- [`docs/16-…-bringup.md`](docs/16-workforce-ai-security-demo-bringup.md) — end-to-end operator runbook.
- [`stack/README.md`](stack/README.md) · [`stack/payload/README.md`](stack/payload/README.md) · [`packer/windows11-template/README.md`](packer/windows11-template/README.md)

## Security notes

- **No secrets in git.** Credentials come from the environment via `op run`; the CP installer and
  `shared.auto.tfvars` are gitignored.
- **No public RDP.** Port 3389 is never internet-facing. Reach the VM over the Proxmox console, your
  own LAN/VPN, optional Tailscale, or Cloudflare Access (authenticated, browser-rendered).
- State is **encrypted at rest** (`encryption.tf` refuses to write plaintext).
