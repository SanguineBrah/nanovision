# Panel port test (sim/tb_panel.v): panel.v with ctrl_regs, as wired in top.v.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$env:PATH = "$(Join-Path $root '.tools\iv\mingw64\bin');$env:PATH"
Push-Location $PSScriptRoot
try {
    $src = 'uart', 'ctrl_regs', 'panel' | ForEach-Object { Join-Path $root "src\$_.v" }
    $vvp = "tb_panel_$PID.vvp"
    & iverilog.exe -g2012 -o $vvp tb_panel.v @src
    if ($LASTEXITCODE) { throw 'compile failed' }
    & vvp.exe -n $vvp | Select-Object -Last 40
} finally { Remove-Item -ErrorAction SilentlyContinue $vvp; Pop-Location }
