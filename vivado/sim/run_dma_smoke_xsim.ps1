param(
    [Parameter(Mandatory=$true)][string]$RunDir,
    [ValidateSet('base','dev')][string]$Profile = 'base',
    [ValidateSet('image','cost')][string]$Channel = 'image',
    [string]$VivadoBin = $env:ANTBASE_VIVADO_BIN
)
$ErrorActionPreference = 'Stop'
if (!$VivadoBin) { $VivadoBin = Split-Path (Get-Command vivado.bat -ErrorAction Stop).Source }
$VivadoBin = (Resolve-Path -LiteralPath $VivadoBin).Path
$run = (Resolve-Path -LiteralPath $RunDir).Path
$project = if ($Profile -eq 'dev') { 'antbase-pl-dev' } else { 'antbase-pl' }
$ipRoot = Join-Path $run "project\$project.gen\sources_1\bd\design_1\ip"
$resetNetlist = Join-Path $ipRoot 'design_1_rst_0\design_1_rst_0_sim_netlist.v'
if ($Channel -eq 'cost' -and $Profile -ne 'dev') { throw 'Cost DMA is available only in the dev profile' }
$instance = if ($Channel -eq 'cost') { 'design_1_cost_dma_0' } else { 'design_1_img_dma_0' }
$dmaNetlist = Join-Path $ipRoot "$instance\${instance}_sim_netlist.v"
$defines = if ($Channel -eq 'cost') { @('-d', 'TEST_COST_DMA') } else { @() }
$work = Join-Path $run "dma-$Channel-xsim"
$null = New-Item -ItemType Directory -Force -Path $work
Push-Location $work
try {
    & (Join-Path $VivadoBin 'xvlog.bat') -sv @defines $resetNetlist $dmaNetlist (Join-Path $VivadoBin '..\data\verilog\src\glbl.v') (Join-Path $PSScriptRoot 'tb_dma_smoke.sv')
    if ($LASTEXITCODE) { throw 'xvlog DMA smoke test failed' }
    & (Join-Path $VivadoBin 'xelab.bat') -L unisims_ver -L unimacro_ver -L secureip tb_dma_smoke glbl -s tb_dma_smoke
    if ($LASTEXITCODE) { throw 'xelab DMA smoke test failed' }
    & (Join-Path $VivadoBin 'xsim.bat') tb_dma_smoke -runall
    if ($LASTEXITCODE -or !(Select-String -LiteralPath 'xsim.log' -SimpleMatch 'TB_DMA_SMOKE_PASS' -Quiet)) {
        throw "DMA smoke simulation failed. See $work\xsim.log"
    }
} finally { Pop-Location }
