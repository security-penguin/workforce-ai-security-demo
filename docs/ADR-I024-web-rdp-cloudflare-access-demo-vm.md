# ADR-I024 — Web-based RDP to the demo VM for team members: cloudflared on the VM + Cloudflare Access

**Status:** Proposed
**Date:** 2026-07-28

---

> **Provenance.** These decision records were written inside a larger private infrastructure estate
> and extracted with the demo. References to other `ADR-I0xx` records (e.g. ADR-I002 for the
> "public edge = Cloudflare, private plane = Tailscale" split, ADR-I005 for encrypted state, ADR-I007
> for on-prem Proxmox hosting) point at decisions in **that** estate and are **not included here** —
> they are kept because they explain *why* this design looks the way it does. Everything you need to
> run the demo is in this repo.


## Context

The Workforce AI Security demo VM (ADR-I023, stack `44-workforce-ai-security-demo`) is reached today
by **operators** via **Tailscale RDP** — `group:operators → tag:demo:3389` (ADR-I002), no public
inbound. That is the right model for operators, but a new need has appeared: give **team members**
(colleagues observing a POV, an SE who isn't an estate operator) **secure access to the running demo
over the web** — *without* making them join the tailnet or install a native RDP client.

Constraints and precedents already in the estate:

- **ADR-I002 split:** the public edge is **Cloudflare**; the private plane is **Tailscale**. Customer-
  and team-facing access belongs on the **Cloudflare edge**, not the operator tailnet. Making
  non-operators join the tailnet with `mstsc` is the operator path used in the wrong place.
- **The VM is cattle** (ADR-I023): rebuilt per POV via `-replace`. First-boot config already runs
  through **Cloudbase-Init userdata**, which injects per-POV secrets (the RDP password and the
  `tag:demo` Tailscale authkey) from sensitive, env-only `TF_VAR`s — never baked into the golden
  template.
- **`20-cloudflare` (edge-as-code) is still a stub.** A named Cloudflare Tunnel + Zero Trust is the
  sanctioned public-edge primitive, but there is no live tunnel infrastructure to hang a gateway off
  yet.

"Web-based RDP" means an authenticated HTTPS session that renders RDP **in the browser** — nothing to
install for the team member. Port `3389` must never be internet-facing.

## Decision

Run **`cloudflared` on the demo VM itself**, exposing local RDP (`127.0.0.1:3389`) as a **Cloudflare
Tunnel** target behind a **Cloudflare Access (Zero Trust)** application. Team members authenticate at
the edge (IdP SSO + MFA + Access policy) and reach RDP through **Cloudflare's browser-rendered RDP**.

The per-POV **tunnel + Access application/policy + DNS** are **tofu-managed** in stack `44` (Cloudflare
provider), and the **tunnel token is injected via the Cloudbase-Init userdata** — exactly like the
Tailscale authkey and the admin password today. The `cloudflared` **binary** may live in the golden
template; the **tunnel credential must not** (it would be shared across all clones) — it is per-VM,
minted on `apply` and revoked on `destroy`, consistent with the cattle model.

Rationale for on-VM `cloudflared` over a cluster-hosted gateway:

- **Self-contained.** The VM carries its own edge — no K3s/Guacamole workload to run, patch, or keep
  on a critical path.
- **Cattle-native.** The tunnel's lifecycle == the VM's lifecycle (mint on apply, revoke on destroy),
  reusing the existing userdata secret-injection pattern rather than inventing a new one.
- **No extra hop.** `cloudflared → localhost:3389`; RDP never traverses the tailnet or the cluster.
- **Operator access is unchanged** — Tailscale RDP for `group:operators` stays exactly as-is.

**Validation gate (why Status: Proposed).** This decision is contingent on confirming that
Cloudflare's **browser-rendered RDP**, on our Zero Trust plan, is:

1. **genuinely clientless** — no WARP install and no local `cloudflared access rdp` listener (either
   would break the "nothing to install, web-based" premise), and
2. **clipboard-capable** — the demo is **paste-driven** and team members need copy/paste.

If either fails, fall back to the alternative below.

## Alternative considered — Apache Guacamole on K3s behind Cloudflare Access

`Cloudflare Access → cloudflared (in K3s) → Guacamole → RDP over Tailscale → VM.` Guacamole guarantees
a **mature HTML5 browser client** (clipboard, file transfer) and **in-session recording** for audit,
and centralizes access across many VMs behind one URL.

Rejected as the *primary* because it adds a **stateful workload** (guacd + webapp + a DB) to operate
and patch, needs the **Tailscale hop** from cluster to VM, and is **not cattle-scoped** — it outlives
any single POV VM. **Retained as the fallback** if the browser-RDP validation gate fails, or if
**session recording** / a **multi-VM portal** later becomes a hard requirement.

### The trade-off, recorded

The core tension is **browser-rendering fidelity + audit vs. operational simplicity**:

| | cloudflared on the VM (primary) | Guacamole on K3s (fallback) |
|---|---|---|
| Browser client | Cloudflare native browser-RDP — **newer; verify clientless + clipboard** | Mature HTML5 (clipboard, file transfer) |
| In-session audit | Connection-level logs only | **Full session recording** |
| Footprint | Just `cloudflared` on the VM | guacd + webapp + DB on the cluster |
| Lifecycle fit | **Cattle-native** (tunnel == VM) | Long-lived, central, multi-VM |
| Network path | `cloudflared → localhost:3389` | Cluster → **Tailscale** → VM:3389 |
| Depends on | Cloudflare plan feature maturity | Self-hosted; plan-independent |

## Consequences

- Stack `44` gains Cloudflare provider resources (tunnel, tunnel config, Access application + policy,
  DNS `CNAME`) and a **new sensitive `TF_VAR`** for the tunnel token, injected via userdata; `Setup.ps1`
  (or the golden template) installs the `cloudflared` **Windows service**.
- **Cloudflare Zero Trust must be configured** with the IdP and an **Access policy** scoping *which*
  team members / email domains may reach the app — least privilege, MFA on.
- RDP still requires **Windows credentials (NLA)**; Cloudflare Access gates the **edge**, not the
  Windows login. Document the per-POV RDP credential hand-off to team members.
- **No public `3389`.** The only exposure is an authenticated HTTPS app; operator Tailscale RDP is
  untouched.
- Stack `44` needs Cloudflare account/Zero-Trust access (provider creds) even though `20-cloudflare`
  is a stub — wire the **minimal Cloudflare provider config into `44`**, or land the shared tunnel
  primitive first.
- **Security-review the Access policy** (who, MFA, session duration, purpose-of-use) before first team
  use, and confirm the validation gate above. Revisit → **Accepted** once browser-RDP is verified, or
  pivot to the Guacamole fallback and re-record.
