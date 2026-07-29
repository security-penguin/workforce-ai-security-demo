# sysprep.ps1 - generalize the image and shut down. Runs LAST in the Packer build.
#
# /generalize strips machine-specific state (SID, computer name, drivers-as-installed) so every
# clone is unique; /oobe + our Cloudbase-Init config mean the clone runs Cloudbase-Init on its
# first boot; /shutdown leaves the VM stopped so the proxmox-iso builder can convert it to a
# template. WinRM drops when the VM powers off - the build step allows that exit.
#
# Cloudbase-Init ships an Unattend.xml that wires it into sysprep's specialize pass; we point
# sysprep at it so Cloudbase-Init reliably runs on the clone.
$ErrorActionPreference = "Stop"

$cbInitUnattend = "C:\Program Files\Cloudbase Solutions\Cloudbase-Init\conf\Unattend.xml"
$sysprep = "$env:SystemRoot\System32\Sysprep\sysprep.exe"

# Remove any prior sysprep state that would make it refuse to re-run during iteration.
Remove-Item "$env:SystemRoot\System32\Sysprep\Panther" -Recurse -Force -ErrorAction SilentlyContinue

$spArgs = @("/generalize", "/oobe", "/shutdown", "/quiet")
if (Test-Path $cbInitUnattend) {
    Write-Host "Running sysprep with the Cloudbase-Init unattend."
    $spArgs += "/unattend:$cbInitUnattend"
} else {
    Write-Warning "Cloudbase-Init Unattend.xml not found - running a plain sysprep. Confirm Cloudbase-Init runs on the clone during validation."
}

Write-Host "sysprep $($spArgs -join ' ')"
Start-Process -FilePath $sysprep -ArgumentList $spArgs -NoNewWindow
# sysprep powers the machine off; give it time and let WinRM drop (the build step tolerates it).
Start-Sleep -Seconds 120
