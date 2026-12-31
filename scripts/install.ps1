$ErrorActionPreference = 'Stop'
$Source = Split-Path -Parent $PSScriptRoot
$Target = Join-Path $env:LOCALAPPDATA 'NovaAI\App'
New-Item -ItemType Directory -Force $Target | Out-Null
foreach ($folder in @('host','agent','skills')) {
  Copy-Item -LiteralPath (Join-Path $Source $folder) -Destination $Target -Recurse -Force
}
$Python = (Get-Command python.exe -ErrorAction Stop).Source
$Launcher = Join-Path $Target 'NovaAIHost.cmd'
@"
@echo off
cd /d "$Target"
"$Python" -m host.gui
"@ | Set-Content -LiteralPath $Launcher -Encoding ascii
$Shortcut = Join-Path ([Environment]::GetFolderPath('StartMenu')) 'Programs\Nova AI Host.lnk'
$Shell = New-Object -ComObject WScript.Shell
$Link = $Shell.CreateShortcut($Shortcut)
$Link.TargetPath = $Launcher
$Link.WorkingDirectory = $Target
$Link.Save()
Write-Host "Installed Nova AI Host: $Target"
