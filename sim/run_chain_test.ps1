# Picture layer end to end (sim/tb_chain.v): CA + compositor + noise field + SDRAM at 128x64, wired
# as in top.v. Checks that show-field displays, per 2x2-cell block, the brightness of the block's
# lower-right cell of the previous frame.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$env:PATH = "$(Join-Path $root '.tools\iv\mingw64\bin');$env:PATH"
Push-Location $PSScriptRoot
try {
    $src = 'sdram', 'sdram_arb', 'seqmul', 'noise_field', 'gp', 'geng', 'feedback', 'lane_ram', 'cyclic_ca', 'video_timing' | ForEach-Object { Join-Path $root "src\$_.v" }
    & iverilog.exe -g2012 -DNO_GOWIN_PRIMS -o tb_chain.vvp tb_chain.v sdram_model.v @src
    if ($LASTEXITCODE) { throw 'compile failed' }
    & vvp.exe -n tb_chain.vvp | Select-Object -Last 4 | Select-Object -First 3
} finally { Pop-Location }
