param(
    [ValidateSet('base','dev')][string] $Profile = 'base',
    [string] $VivadoBin = $env:ANTBASE_VIVADO_BIN
)
$ErrorActionPreference = 'Stop'
if (!$VivadoBin) { $VivadoBin = Split-Path (Get-Command vivado.bat -ErrorAction Stop).Source }
$VivadoBin = (Resolve-Path -LiteralPath $VivadoBin).Path
$plRoot = Split-Path $PSScriptRoot
$runRoot = Join-Path $plRoot 'prj\runs'
New-Item -ItemType Directory -Force -Path $runRoot | Out-Null
$runDir = Join-Path $runRoot ($Profile + '-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
New-Item -ItemType Directory -Path $runDir | Out-Null
$env:ANTBASE_FULL = if ($Profile -eq 'dev') { '1' } else { '0' }
$env:ANTBASE_VIVADO_BIN = $VivadoBin
$env:ANTBASE_SCRIPT = Join-Path $PSScriptRoot 'mk_project.tcl'
$launcher = Join-Path $runDir 'launch.cmd'
@'
@echo off
call "%ANTBASE_VIVADO_BIN%\vivado.bat" -mode batch -nojournal -nolog -source "%ANTBASE_SCRIPT%"
set "rc=%ERRORLEVEL%"
echo ANTBASE_BUILD_EXIT=%rc%
exit /b %rc%
'@ | Set-Content -LiteralPath $launcher -Encoding Ascii
$p = Start-Process -FilePath $env:ComSpec -ArgumentList '/d','/c','launch.cmd' `
    -WorkingDirectory $runDir -RedirectStandardOutput (Join-Path $runDir 'build.log') `
    -RedirectStandardError (Join-Path $runDir 'build.err') -PassThru
[pscustomobject]@{ PID = $p.Id; RunDir = $runDir; Profile = $Profile } | ConvertTo-Json -Compress
