param(
    [string]$VivadoBin = 'E:\Xilinx\Vivado\Vivado\2024.2\bin',
    [string]$Python = 'python'
)

$ErrorActionPreference = 'Stop'
$vivado = (Resolve-Path -LiteralPath $VivadoBin).Path
$pythonExe = (Get-Command $Python -CommandType Application).Source
$rtlPath = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../src/antbase_preprocess.v')).Path
$tbPath = Join-Path $PSScriptRoot 'tb_antbase_preprocess.sv'
$generator = Join-Path $PSScriptRoot 'gen_antbase_preprocess_map.py'
$runDir = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) (
    'antbase-preprocess-xsim-' + [guid]::NewGuid().ToString('N')))).FullName
Write-Host "xsim run directory: $runDir"

function New-TestMap([int]$Width, [int]$Height, [int]$Radius, [string]$ShiftX, [string]$ShiftY) {
    $words = @(& $pythonExe $generator - --width $Width --height $Height --radius $Radius --shift-x $ShiftX --shift-y $ShiftY)
    if ($LASTEXITCODE -ne 0 -or $words.Count -ne ($Width * $Height)) {
        throw "Failed to generate the ${Width}x${Height} test ROM."
    }
    return $words
}

function Invoke-VivadoTool([string]$Tool, [string[]]$Arguments) {
    & (Join-Path $vivado "$Tool.bat") @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Tool failed with exit code $LASTEXITCODE. Logs: $runDir"
    }
}

Push-Location -LiteralPath $runDir
try {
    New-TestMap 33 129 2 '-0.375' '1.5' | Set-Content -LiteralPath 'preprocess_future.mem' -Encoding ascii
    New-TestMap 5 1 0 '0.3125' '0' | Set-Content -LiteralPath 'preprocess_horizontal.mem' -Encoding ascii
    $past = @(New-TestMap 7 9 2 '0.3125' '-1.25')
    $past[4 * 7 + 3] = '3800' # Row code 7 exceeds the legal 0..4 range.
    $past | Set-Content -LiteralPath 'preprocess_past.mem' -Encoding ascii

    Invoke-VivadoTool 'xvlog' @($rtlPath)
    Invoke-VivadoTool 'xvlog' @('--sv', $tbPath)
    Invoke-VivadoTool 'xelab' @('tb_antbase_preprocess', '-s', 'antbase_preprocess_sim')
    Invoke-VivadoTool 'xsim' @('antbase_preprocess_sim', '-runall')
    if (!(Select-String -LiteralPath 'xsim.log' -Pattern '^PREPROCESS_ALL_PASS$' -Quiet)) {
        throw "xsim did not reach PREPROCESS_ALL_PASS. Logs: $runDir"
    }
} finally {
    Pop-Location
}
