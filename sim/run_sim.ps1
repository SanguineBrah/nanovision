# End-to-end HDMI simulation: compile src/top.v (+ Gowin primitive models) with Icarus Verilog,
# record one full frame of TMDS symbols from the serial pins, and decode/check them.
# Uses the mode last configured by build.tcl (src/build_config.vh). 1080p30 takes ~20 minutes.
#   usage: .\sim\run_sim.ps1            (Icarus Verilog expected in .tools\iv\mingw64\bin)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$py = Join-Path $root '.venv\Scripts\python.exe'; if (-not (Test-Path $py)) { $py = 'python' }
$iv   = Join-Path $root '.tools\iv\mingw64\bin'
$env:PATH = "$iv;$env:PATH"
# Gowin's primitive models: $env:GOWIN_SIMLIB, else the default Gowin EDA V1.9.10 install folder
$simlib = if ($env:GOWIN_SIMLIB) { $env:GOWIN_SIMLIB } else { 'C:\Gowin\Gowin_V1.9.10_x64\IDE\simlib\gw2a\prim_sim.v' }

# mode parameters (must match src/top.v's mode table)
$cfg  = Get-Content (Join-Path $root 'src\build_config.vh') -Raw
$vm   = if ($cfg -match 'VIDEO_MODE (\d)') { [int]$Matches[1] } else { 2 }
$mode = @{ 0 = @(1280, 720, 1650, 750, 4); 1 = @(1280, 720, 1980, 750, 19);
           2 = @(1920, 1080, 2200, 1125, 34); 3 = @(640, 480, 800, 525, 1) }[$vm]
$w, $h, $htot, $vtot, $vic = $mode
if ($cfg -match 'NTSC_RATE') { Write-Warning 'NTSC_RATE build: line length differs, checker will flag it' }
$words = $htot * ($vtot + $h + 50)   # partial first frame + vsync + one complete frame + its data island

Push-Location $PSScriptRoot
try {
    $srcs = 'top', 'tmds_encoder', 'video_timing', 'hdmi_tx', 'uart', 'ctrl_regs', 'panel', 'lane_ram', 'cyclic_ca', 'xfade', 'sdram', 'sdram_cdc', 'sdram_test', 'sdram_cal', 'sdram_arb', 'seqmul', 'noise_field', 'i2s_rx', 'feedback', 'gp', 'geng', 'audio_tap', 'smooth', 'oglitch', 'attractor', 'nobrain' |
        ForEach-Object { Join-Path $root "src\$_.v" }
    & iverilog.exe -g2012 -o tb.vvp -I (Join-Path $root 'src') -s tb_top tb_top.v @srcs $simlib
    if ($LASTEXITCODE) { throw 'compile failed' }
    "simulating ${w}x$h ($words symbol periods)..."
    & vvp.exe -n tb.vvp "+words=$words" | Select-Object -Last 2
    & $py check_hdmi.py symbols.txt --w $w --h $h --htotal $htot --vic $vic
    exit $LASTEXITCODE
} finally { Pop-Location }
