# Strange attractor unit test (sim/tb_attr.v): deposits checked against sim/check_attr.py's model.
# -Family 0..7: de Jong, Clifford, IFS, IFS + sine fold, mandala, flame, flame with one swirl, mandala again.
# -Lcd: the LCD build's 800 x 480 (200 x 120 cells).
param([int]$Family = 0, [switch]$Lcd)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent

$py = Join-Path $root '.venv\Scripts\python.exe'; if (-not (Test-Path $py)) { $py = 'python' }
$env:PATH = "$(Join-Path $root '.tools\iv\mingw64\bin');$env:PATH"
Push-Location $PSScriptRoot
try {
    $ndep = if ($Family -in 4, 7) { 1000 } else { 2000 }   # (mandala: 4096 dots a frame, ~1500 paced by rd_row 100)
    $sz = if ($Lcd) { @('-DTB_HA=800', '-DTB_VA=480') } else { @() }
    $env:NV_VIDEO = if ($Lcd) { 'lcd' } else { '' }
    & iverilog.exe -g2012 "-DFAM=3'd$Family" "-DNDEP=$ndep" @sz -o tb_attr.vvp tb_attr.v (Join-Path $root 'src\attractor.v')
    if ($LASTEXITCODE) { throw 'compile failed' }
    & vvp.exe -n tb_attr.vvp | Select-Object -First 1
    & $py check_attr.py attr_out.txt $Family
} finally { Pop-Location }
