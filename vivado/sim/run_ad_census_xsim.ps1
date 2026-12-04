param(
    [string]$VivadoBin = 'E:\Xilinx\Vivado\Vivado\2024.2\bin'
)

$ErrorActionPreference = 'Stop'
$rtl = (Resolve-Path (Join-Path $PSScriptRoot '..\src\ad_census.v')).Path
$testbench = (Resolve-Path (Join-Path $PSScriptRoot 'tb_ad_census.sv')).Path
$work = Join-Path ([System.IO.Path]::GetTempPath()) ('ad-census-xsim-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $work
Write-Host "AD-Census xsim work directory: $work"

Push-Location $work
try {
    & (Join-Path $VivadoBin 'xvlog.bat') -sv $rtl $testbench
    if ($LASTEXITCODE -ne 0) { throw "xvlog failed with exit code $LASTEXITCODE" }
    & (Join-Path $VivadoBin 'xelab.bat') tb_ad_census -s ad_census_selftest
    if ($LASTEXITCODE -ne 0) { throw "xelab failed with exit code $LASTEXITCODE" }
    & (Join-Path $VivadoBin 'xsim.bat') ad_census_selftest -runall
    if ($LASTEXITCODE -ne 0) { throw "xsim failed with exit code $LASTEXITCODE" }
    $log = Join-Path $work 'xsim.log'
    if (-not (Select-String -LiteralPath $log -SimpleMatch 'TB_AD_CENSUS_PASS' -Quiet)) {
        throw "Missing self-test pass marker in $log"
    }
} finally {
    Pop-Location
}
