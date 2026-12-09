param(
    [Parameter(Mandatory=$true)][string]$RunDir,
    [ValidateSet('base','dev')][string]$Profile = 'base',
    [string]$VivadoBin = $env:ANTBASE_VIVADO_BIN
)
$ErrorActionPreference = 'Stop'
if (!$VivadoBin) { $VivadoBin = Split-Path (Get-Command vivado.bat -ErrorAction Stop).Source }
$VivadoBin = (Resolve-Path -LiteralPath $VivadoBin).Path
$run = (Resolve-Path -LiteralPath $RunDir).Path
$plRoot = Split-Path $PSScriptRoot
$project = if ($Profile -eq 'dev') { 'antbase-pl-dev' } else { 'antbase-pl' }
$netlist = Join-Path $run "project\$project.gen\sources_1\bd\design_1\ip\design_1_rst_0\design_1_rst_0_sim_netlist.v"
$work = Join-Path $run 'reset-release-xsim'
$null = New-Item -ItemType Directory -Force -Path $work
Push-Location $work
try {
    & (Join-Path $VivadoBin 'xvlog.bat') -sv $netlist (Join-Path $VivadoBin '..\data\verilog\src\glbl.v') (Join-Path $PSScriptRoot 'tb_reset_release.sv')
    if ($LASTEXITCODE) { throw 'xvlog reset test failed' }
    & (Join-Path $VivadoBin 'xelab.bat') -L unisims_ver tb_reset_release glbl -s tb_reset_release
    if ($LASTEXITCODE) { throw 'xelab reset test failed' }
    & (Join-Path $VivadoBin 'xsim.bat') tb_reset_release -runall
    if ($LASTEXITCODE -or !(Select-String -LiteralPath 'xsim.log' -SimpleMatch 'TB_RESET_RELEASE_PASS' -Quiet)) {
        throw "Reset simulation failed. See $work\xsim.log"
    }
} finally { Pop-Location }
