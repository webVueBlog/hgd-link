# Windows build diagnostics

This directory is the starting point for the Windows host + client port. There is
**no Windows build or installer yet**; do not publish one until the gates in
[docs/INTERNET.md](../docs/INTERNET.md) pass.

## What to run on Windows 10/11

Open **PowerShell** in the repository root (no admin required for most checks)
and run:

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\diagnose.ps1
```

The script only reads local state: Windows edition/architecture, OpenSSH
service/port/firewall, authorized-keys location, Visual Studio/CMake, Tailscale,
GPU, disk space and optional Windows SDK paths. It does not change settings and
does not print file contents.

Paste the output into issue #17 (or a new issue). Redact the computer name,
username or IP if you prefer; the versions/services are the useful part.

## If OpenSSH is not available

In an **admin** PowerShell:

```powershell
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
Start-Service sshd
Set-Service -Name sshd -StartupType Automatic
New-NetFirewallRule -Name sshd -DisplayName "OpenSSH Server" `
  -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22
```

For a normal user, add the temporary public key to
`$env:USERPROFILE\.ssh\authorized_keys`. For an administrator account, use
`C:\ProgramData\ssh\administrators_authorized_keys` with the correct ACL. Never
send a password in chat.

## Build stack (planned)

C++20 + CMake, because DXGI Desktop Duplication, Media Foundation, WASAPI and
SendInput are native Windows APIs. A C#/.NET client is possible but adds COM
interop cost. The first milestone is a **control-plane reference client**
(auth v2, host proof, display list, input), then H.264 video/render, then
audio/files/clipboard, then DXGI host capture.

See [docs/WINDOWS.md](../docs/WINDOWS.md), [docs/INTERNET.md](../docs/INTERNET.md)
and issue #17.
