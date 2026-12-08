# HGD Link Windows diagnostics. Read-only; run in PowerShell.
# Usage: powershell -ExecutionPolicy Bypass -File .\windows\diagnose.ps1
$ErrorActionPreference = "Continue"
function Section($name) { ""; "=== $name ===" }

Section "System"
"Timestamp: $(Get-Date -Format o)"
"Computer: $env:COMPUTERNAME"
"User: $env:USERNAME"
"OS: $([System.Environment]::OSVersion.VersionString)"
"Arch: $env:PROCESSOR_ARCHITECTURE"
try {
  Get-CimInstance Win32_OperatingSystem |
    Select-Object Caption, Version, BuildNumber, OSArchitecture |
    Format-List
} catch { "OS query failed: $($_.Exception.Message)" }
try { "PowerShell: $($PSVersionTable.PSVersion)" } catch {}

Section "Admin / developer mode"
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
"IsAdmin: $($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))"
try {
  $dev = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' -ErrorAction Stop
  "DeveloperMode: $($dev.AllowDevelopmentWithoutDevLicense)"
} catch { "DeveloperMode: unknown" }

Section "OpenSSH"
try { Get-Service sshd | Select-Object Name, Status, StartType | Format-List } catch { "sshd service: not found" }
try { Get-Service ssh-agent | Select-Object Name, Status, StartType | Format-List } catch { "ssh-agent: not found" }
try { & ssh -V 2>&1 } catch { "ssh client: not found" }
try {
  $listen = Get-NetTCPConnection -LocalPort 22 -State Listen -ErrorAction Stop
  "Port22Listen: $($listen.Count) endpoint(s)"
} catch { "Port22Listen: none" }
try {
  $rule = Get-NetFirewallRule -Name 'sshd' -ErrorAction Stop
  "FirewallRule: $($rule.DisplayName) $($rule.Enabled) $($rule.Direction) $($rule.Action)"
} catch { "FirewallRule sshd: not found" }

Section "Authorized keys (existence only)"
$userKeys = Join-Path $env:USERPROFILE '.ssh\authorized_keys'
"UserKeys: $userKeys exists=$(Test-Path $userKeys)"
$adminKeys = 'C:\ProgramData\ssh\administrators_authorized_keys'
"AdminKeys: $adminKeys exists=$(Test-Path $adminKeys)"
if (Test-Path $userKeys) {
  "UserKeysLines: $((Get-Content $userKeys | Measure-Object -Line).Lines)"
}
if (Test-Path $adminKeys) {
  "AdminKeysLines: $((Get-Content $adminKeys | Measure-Object -Line).Lines)"
}

Section "Build tools"
"vswhere: $(Test-Path "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe")"
try {
  & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" `
    -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
    -property installationPath 2>$null
} catch { "VS C++ workload: not found" }
foreach ($cmd in @('cmake','ninja','cl','git','winget','dotnet','tailscale')) {
  $found = Get-Command $cmd -ErrorAction SilentlyContinue
  if ($found) { "$cmd: $($found.Source)" } else { "$cmd: not found" }
}
try { "dotnet SDKs:"; & dotnet --list-sdks 2>$null } catch {}
try { "winget: $(& winget --version 2>$null)" } catch {}

Section "SDK paths"
$sdkRoot = "${env:ProgramFiles(x86)}\Windows Kits\10\Include"
if (Test-Path $sdkRoot) {
  "WindowsKits10: $($(Get-ChildItem $sdkRoot -Directory | Select-Object -ExpandProperty Name) -join ', ')"
} else { "WindowsKits10: not found" }

Section "Network / Tailscale"
try {
  Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.IPAddress -notlike '127.*' } |
    Select-Object InterfaceAlias, IPAddress | Format-Table -AutoSize
} catch {}
try { & tailscale ip -4 2>$null } catch { "tailscale ip: unavailable" }

Section "GPU / disk"
try {
  Get-CimInstance Win32_VideoController |
    Select-Object Name, DriverVersion, AdapterRAM | Format-List
} catch {}
try {
  Get-PSDrive C | Select-Object Used, Free | Format-List
} catch {}

Section "Done"
"Read-only diagnostics complete. Redact computer/user/IP before sharing if desired."
