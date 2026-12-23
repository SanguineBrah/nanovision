# Music phase portrait unit test (sim/tb_portrait.v, checked by sim/check_portrait.py).
# -Pf N: the low-pass (0 off .. 3); -Auto: delay and gain from the music; -Win: the short window.
param([int]$Pa = 20, [int]$Pb = 0xD0, [int]$Pf = 0, [switch]$Auto, [switch]$Win)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent

$py = Join-Path $root '.venv\Scripts\python.exe'; if (-not (Test-Path $py)) { $py = 'python' }
$env:PATH = "$(Join-Path $root '.tools\iv\mingw64\bin');$env:PATH"
Push-Location $PSScriptRoot
try {
    & iverilog.exe -g2012 "-DPA=8'd$Pa" "-DPB=8'd$Pb" "-DPF=2'd$Pf" "-DPAUTO=1'b$([int][bool]$Auto)" "-DPWIN=1'b$([int][bool]$Win)" -o tb_portrait.vvp tb_portrait.v (Join-Path $root 'src\attractor.v')
    if ($LASTEXITCODE) { throw 'compile failed' }
    & vvp.exe -n tb_portrait.vvp | Select-Object -Last 2
    & $py check_portrait.py $Pa $Pb $Pf $([int][bool]$Auto) $([int][bool]$Win)
} finally { Pop-Location }
