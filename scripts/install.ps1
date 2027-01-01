param([switch]$AutoStart)
$ErrorActionPreference = 'Stop'
$Source = Split-Path -Parent $PSScriptRoot
$Target = Join-Path $env:LOCALAPPDATA 'NovaAI\App'
New-Item -ItemType Directory -Force $Target | Out-Null
foreach ($folder in @('host','agent','skills','relay')) {
  Copy-Item -LiteralPath (Join-Path $Source $folder) -Destination $Target -Recurse -Force
}
$ScriptsTarget = Join-Path $Target 'scripts'
New-Item -ItemType Directory -Force $ScriptsTarget | Out-Null
Copy-Item -LiteralPath (Join-Path $Source 'scripts\create_tls.py') -Destination $ScriptsTarget -Force
$Python = (Get-Command python.exe -ErrorAction Stop).Source
$Launcher = Join-Path $Target 'NovaAIHost.cmd'
@"
@echo off
cd /d "$Target"
"$Python" -m host.gui %*
"@ | Set-Content -LiteralPath $Launcher -Encoding ascii
$Shortcut = Join-Path ([Environment]::GetFolderPath('StartMenu')) 'Programs\Nova AI Host.lnk'
$Shell = New-Object -ComObject WScript.Shell
$Link = $Shell.CreateShortcut($Shortcut)
$Link.TargetPath = $Launcher
$Link.WorkingDirectory = $Target
$Link.Save()
if ($AutoStart) {
  $Startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'Nova AI Host.lnk'
  $AutoLink = $Shell.CreateShortcut($Startup)
  $AutoLink.TargetPath = $Launcher
  $AutoLink.Arguments = '--autostart'
  $AutoLink.WorkingDirectory = $Target
  $AutoLink.Save()
}
Write-Host "Installed Nova AI Host: $Target"
