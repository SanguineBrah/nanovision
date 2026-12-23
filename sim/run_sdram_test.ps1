# SDRAM controller + self-test against the behavioural model (sim/sdram_model.v): calibration
# sweep over the 8 read-capture settings, plus the model's timing-rule checks. ~1 minute.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$env:PATH = "$(Join-Path $root '.tools\iv\mingw64\bin');$env:PATH"
Push-Location $PSScriptRoot
try {
    & iverilog.exe -g2012 -DNO_GOWIN_PRIMS -o tb_sdram.vvp tb_sdram.v sdram_model.v (Join-Path $root 'src\sdram.v') (Join-Path $root 'src\sdram_test.v')
    if ($LASTEXITCODE) { throw 'compile failed' }
    & vvp.exe -n tb_sdram.vvp | Select-Object -Last 11
} finally { Pop-Location }
