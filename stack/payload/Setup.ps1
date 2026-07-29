# Setup.ps1 - first-boot app bootstrap for the Workforce-AI-Security demo VM (ADR-I023).
#
# COMMITTED + NON-SECRET. Invoked from the payload CD by the tofu-rendered Cloudbase-Init userdata
# (which has already set the RDP password + joined Tailscale). This script does the app install:
#   1. Copy the committed demo payload to C:\CheckPointDemo\
#   2. Install the Check Point agent from the CD (config-driven: MSI -> msiexec /qn, EXE -> vendor switch)
#   3. Install Python + Playwright + a Chromium browser
#   4. Register (do NOT run) a scheduled task the SE triggers live during the customer meeting
#
# Config comes from demo-config.json on the CD (written by build-payload-iso.sh from the tofu vars),
# so this file stays static/committed. Idempotent-ish: safe to re-run.
$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"

$demoDir = "C:\CheckPointDemo"
New-Item -ItemType Directory -Force -Path $demoDir | Out-Null
$log = Join-Path $demoDir "setup.log"
function Log($m) { "$([DateTime]::UtcNow.ToString('o')) $m" | Tee-Object -FilePath $log -Append }
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$cdRoot = $PSScriptRoot   # the CD this script runs from
Log "=== Setup.ps1 start (CD=$cdRoot) ==="

# -- 1. Copy committed payload to C:\CheckPointDemo\ --------------------------
foreach ($item in @("run_demo.py", "run_desktop_demo.py", "prompts", "requirements.txt", "README.md")) {
    $src = Join-Path $cdRoot $item
    if (Test-Path $src) { Copy-Item $src -Destination $demoDir -Recurse -Force }
}
Log "payload copied to $demoDir"

# -- 2. Check Point agent (config-driven) -------------------------------------
$cfg = @{}
$cfgPath = Join-Path $cdRoot "demo-config.json"
if (Test-Path $cfgPath) { $cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json }
$cpName = $cfg.cp_installer_filename
$cpArgs = $cfg.cp_installer_silent_args
$cpCreateMsi = [bool]$cfg.cp_installer_create_msi

if ($cpName) {
    $cpPath = Join-Path $cdRoot "checkpoint\$cpName"
    if (Test-Path $cpPath) {
        if ($cpCreateMsi) {
            # Check Point Workforce AI Security: CheckPoint_Installer.exe is NOT directly
            # silent-installable. Copy it off the read-only CD, generate an MSI via '<exe> /CreateMsi'
            # (produces EPS.msi), then install that MSI silently.
            $work = Join-Path $demoDir "cp-installer"
            New-Item -ItemType Directory -Force -Path $work | Out-Null
            Copy-Item (Join-Path $cdRoot "checkpoint\*") -Destination $work -Recurse -Force
            $localExe = Join-Path $work $cpName
            Log "generating MSI: $cpName /CreateMsi"
            Start-Process $localExe -ArgumentList "/CreateMsi" -Wait -WorkingDirectory $work
            $msi = Get-ChildItem $work -Filter *.msi -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($msi) {
                Log "installing generated MSI: $($msi.Name)"
                $p = Start-Process msiexec.exe -ArgumentList "/i `"$($msi.FullName)`" /qn /norestart" -Wait -PassThru
                Log "Check Point MSI install exit code: $($p.ExitCode)"
            } else {
                Log "ERROR: '$cpName /CreateMsi' produced no .msi in $work"
            }
        } elseif ($cpName -match '\.msi$') {
            $a = if ($cpArgs) { $cpArgs } else { "/qn /norestart" }
            Log "installing Check Point MSI: $cpName (args='$a')"
            $p = Start-Process msiexec.exe -ArgumentList "/i `"$cpPath`" $a" -Wait -PassThru
            Log "Check Point installer exit code: $($p.ExitCode)"
        } else {
            # EXE that self-silent-installs: the vendor silent switch MUST come from config.
            Log "installing Check Point EXE: $cpName (args='$cpArgs')"
            $p = Start-Process $cpPath -ArgumentList $cpArgs -Wait -PassThru
            Log "Check Point installer exit code: $($p.ExitCode)"
        }
    } else {
        Log "WARN: cp_installer_filename='$cpName' but $cpPath not on CD - skipping"
    }
} else {
    Log "no CP installer configured - skipping agent install (browser-automation dry-run mode)"
}

# -- 3. VC++ Redistributable + Python + Playwright + Chromium -----------------
# Playwright's Chromium needs the Visual C++ runtime (msvcp140_1.dll etc.); a clean Windows lacks
# it, so install the redistributable BEFORE the browsers or `playwright install` fails host
# validation with "Host system is missing dependencies ... msvcp140_1.dll".
try {
    $vcInst = Join-Path $env:TEMP "vc_redist.x64.exe"
    Log "installing Visual C++ Redistributable (x64)"
    Invoke-WebRequest -Uri "https://aka.ms/vs/17/release/vc_redist.x64.exe" -OutFile $vcInst -UseBasicParsing
    Start-Process $vcInst -ArgumentList "/install","/quiet","/norestart" -Wait
    # Playwright's Chromium needs the CRT; the desktop driver's pywinauto -> win32ui also needs the
    # MFC runtime (mfc140u.dll). A plain /install sometimes lands only the CRT, so if MFC is missing
    # force a /repair, which pulls it in.
    if (-not (Test-Path "C:\Windows\System32\mfc140u.dll")) {
        Log "MFC (mfc140u.dll) missing after install - running vc_redist /repair"
        Start-Process $vcInst -ArgumentList "/repair","/quiet","/norestart" -Wait
    }
    Log "VC++ Redistributable installed (MFC present: $([bool](Test-Path 'C:\Windows\System32\mfc140u.dll')))"
} catch { Log "WARN installing VC++ Redistributable: $_" }

$pyVer = "3.12.7"
$pyExe = "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe"
if (-not (Test-Path $pyExe)) { $pyExe = "C:\Python312\python.exe" }
if (-not (Test-Path $pyExe)) {
    try {
        $pyUrl = "https://www.python.org/ftp/python/$pyVer/python-$pyVer-amd64.exe"
        $pyInst = Join-Path $env:TEMP "python-$pyVer-amd64.exe"
        Log "downloading Python $pyVer"
        Invoke-WebRequest -Uri $pyUrl -OutFile $pyInst -UseBasicParsing
        Start-Process $pyInst -ArgumentList "/quiet InstallAllUsers=1 PrependPath=1 Include_pip=1 TargetDir=C:\Python312" -Wait
        $pyExe = "C:\Python312\python.exe"
        Log "Python installed to C:\Python312"
    } catch { Log "ERROR installing Python: $_" }
}

if (Test-Path $pyExe) {
    try {
        # Install the Playwright browser to a MACHINE-WIDE path, not the per-user default. Setup.ps1
        # runs as SYSTEM (Cloudbase-Init), so the default install lands in the SYSTEM profile's
        # ms-playwright and the interactive operator (running the demo as Administrator over RDP)
        # can't find the browser ("Executable doesn't exist / run playwright install"). A machine env
        # var is inherited by every user session, so both the SYSTEM install and the operator's run
        # resolve the same C:\ms-playwright.
        [Environment]::SetEnvironmentVariable('PLAYWRIGHT_BROWSERS_PATH', 'C:\ms-playwright', 'Machine')
        $env:PLAYWRIGHT_BROWSERS_PATH = 'C:\ms-playwright'
        & $pyExe -m pip install --upgrade pip *>> $log
        & $pyExe -m pip install -r (Join-Path $demoDir "requirements.txt") *>> $log
        # pywinauto (run_desktop_demo.py) depends on pywin32, whose win32ui/pythoncom/pywintypes
        # DLLs must be registered into System32 - pip does NOT run pywin32's post-install step, so
        # win32ui fails with "DLL load failed" until we run it here.
        $pywin32pi = Join-Path (Split-Path $pyExe -Parent) "Scripts\pywin32_postinstall.py"
        if (Test-Path $pywin32pi) {
            & $pyExe $pywin32pi -install *>> $log
            Log "pywin32 post-install completed (win32ui/pythoncom registered)"
        } else {
            Log "WARN pywin32_postinstall.py not found at $pywin32pi"
        }
        & $pyExe -m playwright install chromium *>> $log
        Log "Playwright + Chromium installed to C:\ms-playwright (machine-wide)"
    } catch { Log "ERROR installing Playwright: $_" }
} else {
    Log "ERROR: python not available - Playwright not installed"
}

# -- 4. Register (do NOT run) the SE-triggered scheduled task -----------------
# Runs ONLY when a user is logged on (headed browser needs an interactive RDP session) and ONLY on
# demand - no trigger. The SE starts it live: Task Scheduler -> Run, or `Start-ScheduledTask
# -TaskName CheckPointDemo` (or the desktop shortcut below).
try {
    $taskName = "CheckPointDemo"
    $action = New-ScheduledTaskAction -Execute $pyExe `
        -Argument "`"$demoDir\run_demo.py`"" -WorkingDirectory $demoDir
    $principal = New-ScheduledTaskPrincipal -GroupId "Users" -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 2)
    Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Force | Out-Null
    Log "registered on-demand scheduled task '$taskName' (NOT started)"

    # Convenience: a desktop shortcut for the SE to launch the demo after RDP.
    $public = [Environment]::GetFolderPath("CommonDesktopDirectory")
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut((Join-Path $public "Run Check Point Demo.lnk"))
    $lnk.TargetPath = $pyExe
    $lnk.Arguments = "`"$demoDir\run_demo.py`""
    $lnk.WorkingDirectory = $demoDir
    $lnk.Save()
    Log "created desktop shortcut 'Run Check Point Demo'"
} catch { Log "ERROR registering task/shortcut: $_" }

Log "=== Setup.ps1 end ==="
