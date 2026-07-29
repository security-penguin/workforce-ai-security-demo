# `files/` — operator-supplied Check Point agent installer (per POV, NOT committed)

Drop the Check Point Workforce-AI-Security agent installer here before `apply`, then set the matching
vars in your env or a local `*.tfvars` (never committed). Three shapes are supported:

**A. Check Point Workforce AI Security (`CheckPoint_Installer.exe`) — the usual case.** This exe is
NOT directly silent-installable: it first generates an MSI (`CheckPoint_Installer.exe /CreateMsi` ->
`EPS.msi`), which is then deployed with `msiexec /i EPS.msi /qn /norestart`. `Setup.ps1` does both on
the VM when you set the flag — so you just drop the exe:
```
files/CheckPoint_Installer.exe
```
```hcl
cp_installer_filename    = "CheckPoint_Installer.exe"
cp_installer_create_msi  = true     # Setup.ps1 runs /CreateMsi then msiexec /i <generated>.msi /qn /norestart
```

**B. A ready `.msi`.**
```hcl
cp_installer_filename    = "EPS.msi"     # e.g. if you generated the MSI yourself
cp_installer_silent_args = ""            # Setup.ps1 uses `/qn /norestart`
```

**C. An exe that self-silent-installs.**
```hcl
cp_installer_filename    = "some-agent.exe"
cp_installer_silent_args = "/S"          # the vendor's silent switch
```

Everything in this directory except this README is **gitignored** — the installer is licensed and
customer-specific and must never enter git. It is baked into the demo payload ISO at `apply` time and
installed by `Setup.ps1` on the VM's first boot.

Leave `cp_installer_filename` empty to build the VM without the agent (useful for dry-running just the
Playwright automation) — `Setup.ps1` logs and skips the install.

Confirm the exact installer filename **and silent-install switches** for the specific CP product/
version per POV — they vary by package.
