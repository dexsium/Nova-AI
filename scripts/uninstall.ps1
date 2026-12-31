$ErrorActionPreference='Stop'
$Base = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'NovaAI'))
$Target = [IO.Path]::GetFullPath((Join-Path $Base 'App'))
if ($Target -ne (Join-Path $Base 'App')) { throw 'Unexpected path' }
if (Test-Path -LiteralPath $Target) { Remove-Item -LiteralPath $Target -Recurse -Force }
$Shortcut = Join-Path ([Environment]::GetFolderPath('StartMenu')) 'Programs\Nova AI Host.lnk'
if (Test-Path -LiteralPath $Shortcut) { Remove-Item -LiteralPath $Shortcut -Force }
Write-Host 'Application removed. User data retained.'
