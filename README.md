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
  correct clock/timezone, RDP, Tailscale.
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
| Tailscale *(optional)* | Operator RDP over the tailnet. |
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

## Customising for a customer

- `placeholder_company` in the prompt library substitutes `{company}` in every prompt.
- Add/remove categories and prompts; tag each with the target site(s).
- **Keep everything synthetic.** Never put real customer data, real PII, or live secrets in the library.

Some prompts store credential-shaped values **split** under a `parts:` map and the drivers re-join them
at run time — so secret scanners stay green on the repo while the AI chat still receives the full value.
Keep that convention for any new credential-like test data, and never put a *real* secret there.

## The toolbox image

`make` runs everything in a container. Set `IMAGE` to one that has `tofu`, `genisoimage`, and (for the
template build) `packer`:

```sh
make IMAGE=your-registry/your-toolbox:tag validate
```

## Documentation

- [`docs/ADR-I023…`](docs/ADR-I023-workforce-ai-security-demo-windows-vm.md) — why a Packer golden template + per-POV tofu clone.
- [`docs/ADR-I024…`](docs/ADR-I024-web-rdp-cloudflare-access-demo-vm.md) — browser-based RDP via Cloudflare Access, **including the five corrections** that make it actually work.
- [`docs/16-…-bringup.md`](docs/16-workforce-ai-security-demo-bringup.md) — end-to-end operator runbook.
- [`stack/README.md`](stack/README.md) · [`stack/payload/README.md`](stack/payload/README.md) · [`packer/windows11-template/README.md`](packer/windows11-template/README.md)

## Security notes

- **No secrets in git.** Credentials come from the environment via `op run`; the CP installer and
  `shared.auto.tfvars` are gitignored.
- **No public RDP.** Port 3389 is never internet-facing — operators use Tailscale; team members use
  Cloudflare Access (authenticated, browser-rendered).
- State is **encrypted at rest** (`encryption.tf` refuses to write plaintext).
