param(
    [ValidateSet('all','testsrc','dev','peripherals','fifo')][string]$Suite = 'all',
    [string]$VivadoBin = 'E:\Xilinx\Vivado\Vivado\2024.2\bin'
)
$ErrorActionPreference = 'Stop'
$plRoot = Split-Path $PSScriptRoot
$runRoot = Join-Path $plRoot ('prj\runs\sim-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
$null = New-Item -ItemType Directory -Force -Path $runRoot
$peripheral = @('antbase_peripherals','stereo_trigger','debounce','pwm_light','step_motor')
$rtl = @{
    testsrc = @('antbase_testsrc')
    dev = $peripheral + @('antbase_dev','antbase_stereo_pipe','camera_fifo','antbase_preprocess','ad_census')
    peripherals = $peripheral
    fifo = @('camera_fifo')
}
$top = @{testsrc='tb_antbase_testsrc'; dev='tb_antbase_dev'; peripherals='tb_antbase_peripherals'; fifo='tb_camera_fifo'}
$marker = @{testsrc='TB_ALL_PASS'; dev='TB_ANTBASE_DEV_PASS'; peripherals='TB_ANTBASE_PERIPHERALS_PASS'; fifo='TB_CAMERA_FIFO_PASS'}
$selected = if ($Suite -eq 'all') { @('testsrc','dev','peripherals','fifo') } else { @($Suite) }
foreach ($name in $selected) {
    $work = Join-Path $runRoot $name
    $null = New-Item -ItemType Directory $work
    $files = @($rtl[$name] | ForEach-Object { Join-Path $plRoot "src\$_.v" })
    $extraTops = @()
    if ($name -eq 'fifo') {
        $data = Join-Path (Split-Path $VivadoBin) 'data'
        $xpm = Join-Path $data 'ip\xpm'
        $files = @((Join-Path $data 'verilog\src\glbl.v'),
                   (Join-Path $xpm 'xpm_cdc\hdl\xpm_cdc.sv'),
                   (Join-Path $xpm 'xpm_memory\hdl\xpm_memory.sv'),
                   (Join-Path $xpm 'xpm_fifo\hdl\xpm_fifo.sv')) + $files
        $extraTops = @('glbl')
    }
    $topName = $top[$name]
    $tbSuffix = if ($name -eq 'testsrc') { 'v' } else { 'sv' }
    $tb = Join-Path $PSScriptRoot "$topName.$tbSuffix"
    Push-Location $work
    try {
        & (Join-Path $VivadoBin 'xvlog.bat') -sv @files $tb
        if ($LASTEXITCODE) {throw "xvlog failed for $name"}
        & (Join-Path $VivadoBin 'xelab.bat') $topName @extraTops -s $topName
        if ($LASTEXITCODE) {throw "xelab failed for $name"}
        & (Join-Path $VivadoBin 'xsim.bat') $topName -runall
        if ($LASTEXITCODE -or !(Select-String -LiteralPath 'xsim.log' -SimpleMatch $marker[$name] -Quiet)) {
            throw "xsim failed for $name. See $work\xsim.log"
        }
    } finally { Pop-Location }
}
Write-Host "Regression logs: $runRoot"
