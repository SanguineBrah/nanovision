# End-to-end simulation of the LCD build: compile src/top.v with `LCD (mode 4, 800 x 480; its own config in
# sim/lcd_cfg, so src/build_config.vh -- the last real build's -- is left alone) + Gowin's primitive models,
# record the panel pins at each DCLK fall for three content frames (six panel frames), and check them (sim/check_lcd.py).
#   usage: .\sim\run_lcd_sim.ps1            (Icarus Verilog expected in .tools\iv\mingw64\bin; ~25 minutes)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$py = Join-Path $root '.venv\Scripts\python.exe'; if (-not (Test-Path $py)) { $py = 'python' }
$iv   = Join-Path $root '.tools\iv\mingw64\bin'
$env:PATH = "$iv;$env:PATH"
# Gowin's primitive models: $env:GOWIN_SIMLIB, else the default Gowin EDA V1.9.10 install folder
$simlib = if ($env:GOWIN_SIMLIB) { $env:GOWIN_SIMLIB } else { 'C:\Gowin\Gowin_V1.9.10_x64\IDE\simlib\gw2a\prim_sim.v' }

Push-Location $PSScriptRoot
try {
    New-Item -ItemType Directory -Force lcd_cfg | Out-Null
    "// sim/run_lcd_sim.ps1: the LCD build's configuration (as build.tcl lcd)`n``define HDMI_MODE 1`n``define VIDEO_MODE 4`n``define ELVDS`n``define LCD`n``define CELL2`n``define FSTORE`n``define SD2X`n``define SD100" |
        Set-Content -Encoding ascii lcd_cfg\build_config.vh
    $srcs = 'top', 'lcd_out', 'video_timing', 'uart', 'ctrl_regs', 'panel', 'lane_ram', 'cyclic_ca', 'xfade', 'sdram', 'sdram_cdc', 'sdram_test', 'sdram_cal', 'sdram_arb', 'seqmul', 'noise_field', 'i2s_rx', 'feedback', 'gp', 'geng', 'audio_tap', 'smooth', 'oglitch', 'attractor', 'nobrain' |
        ForEach-Object { Join-Path $root "src\$_.v" }
    & iverilog.exe -g2012 -o tb_lcd.vvp -I lcd_cfg -I (Join-Path $root 'src') -s tb_top_lcd tb_top_lcd.v sdram_model.v @srcs $simlib
    if ($LASTEXITCODE) { throw 'compile failed' }
    $dclks = 1100 * (3 * 1125 + 60)       # three content frames: the first stored is shown (twice) in the third
    "simulating 800x480 ($dclks DCLK)..."
    & vvp.exe -n tb_lcd.vvp "+dclks=$dclks" | Select-Object -Last 2
    & $py check_lcd.py lcd.txt
    exit $LASTEXITCODE
} finally { Pop-Location }
