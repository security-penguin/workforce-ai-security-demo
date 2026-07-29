# install-cloudbase-init.ps1 - install + configure Cloudbase-Init (the Windows cloud-init).
#
# ADR-I023: on Windows, Cloudbase-Init stands in for the Ansible/cloud-init split the Linux VMs
# use. On the per-POV clone's FIRST boot it reads the Proxmox cloud-init drive and runs the plain
# PowerShell userdata the tofu stack passes in (Setup.ps1) via the UserDataPlugin. It also resets
# the local admin password from the cloud-init metadata (SetUserPasswordPlugin) - which is what
# invalidates the build-time password baked into the template. See ADR-I023 security notes.
#
# LIVE-VALIDATION HOTSPOTS (README checklist): the metadata service class that actually reads the
# Proxmox cloud-init disk (NoCloud vs ConfigDrive) and whether the userdata runs as expected are
# the things to confirm on a real clone.
$ErrorActionPreference = "Stop"

$url      = $env:CLOUDBASE_INIT_MSI_URL
$wantHash = $env:CLOUDBASE_INIT_MSI_SHA256
$adminUser = $env:CLOUDBASE_INIT_USERNAME
if (-not $url) { throw "CLOUDBASE_INIT_MSI_URL not set" }
if (-not $adminUser) { $adminUser = "Administrator" }

$msi = Join-Path $env:TEMP "CloudbaseInitSetup.msi"
Write-Host "Downloading Cloudbase-Init from $url"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Invoke-WebRequest -Uri $url -OutFile $msi -UseBasicParsing

if ($wantHash) {
    $got = (Get-FileHash -Algorithm SHA256 -Path $msi).Hash.ToLower()
    if ($got -ne $wantHash.ToLower()) {
        throw "Cloudbase-Init MSI sha256 mismatch: got $got, expected $wantHash"
    }
    Write-Host "Cloudbase-Init MSI sha256 verified."
} else {
    Write-Warning "CLOUDBASE_INIT_MSI_SHA256 empty - installing UNVERIFIED. Pin it before the release build (README)."
}

# Install the service running as LocalSystem. RUN_SYSPREP=0: we run our own sysprep.ps1 last; we do
# NOT want the MSI to launch its own sysprep here.
Write-Host "Installing Cloudbase-Init"
$msiArgs = "/i `"$msi`" /qn /norestart RUN_SERVICE_AS_LOCAL_SYSTEM=1 LOGGINGCONF=1"
$p = Start-Process msiexec.exe -ArgumentList $msiArgs -Wait -PassThru
if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) {
    throw "Cloudbase-Init install failed with exit code $($p.ExitCode)"
}

$confDir = "C:\Program Files\Cloudbase Solutions\Cloudbase-Init\conf"

# Main config: read the Proxmox cloud-init drive (NoCloud/ConfigDrive), run the tofu-supplied
# PowerShell userdata, and reset the local admin password from the metadata.
$mainConf = @"
[DEFAULT]
username=$adminUser
groups=Administrators
inject_user_password=true
first_logon_behaviour=no
config_drive_raw_hhd=true
config_drive_cdrom=true
config_drive_vfat=true
bsdtar_path=C:\Program Files\Cloudbase Solutions\Cloudbase-Init\bin\bsdtar.exe
mtools_path=C:\Program Files\Cloudbase Solutions\Cloudbase-Init\bin\
verbose=true
debug=true
logdir=C:\Program Files\Cloudbase Solutions\Cloudbase-Init\log\
logfile=cloudbase-init.log
default_log_levels=comtypes=INFO,suds=INFO,iso8601=WARN,requests=WARN
local_scripts_path=C:\Program Files\Cloudbase Solutions\Cloudbase-Init\LocalScripts\
metadata_services=cloudbaseinit.metadata.services.nocloudservice.NoCloudConfigDriveService,cloudbaseinit.metadata.services.configdrive.ConfigDriveService
plugins=cloudbaseinit.plugins.common.mtu.MTUPlugin,cloudbaseinit.plugins.windows.createuser.CreateUserPlugin,cloudbaseinit.plugins.common.setuserpassword.SetUserPasswordPlugin,cloudbaseinit.plugins.common.sethostname.SetHostNamePlugin,cloudbaseinit.plugins.common.userdata.UserDataPlugin,cloudbaseinit.plugins.common.localscripts.LocalScriptsPlugin
allow_reboot=false
stop_service_on_exit=false
"@

Set-Content -Path (Join-Path $confDir "cloudbase-init.conf") -Value $mainConf -Encoding ASCII
Write-Host "Wrote cloudbase-init.conf targeting local admin '$adminUser'."

# Make sure the service is set to run on every boot (the demo VM's first boot after clone).
Set-Service -Name cloudbase-init -StartupType Automatic
Write-Host "Cloudbase-Init installed and configured."
