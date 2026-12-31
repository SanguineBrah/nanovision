# End-to-end simulation of the 720p build (build.tcl hd720): compile src/top.v with `HD720 (mode 5: 1280 x 720 composed
# at ~30 Hz, stored in the SDRAM and sent twice as 720p60; its own config in sim/hd720_cfg, so src/build_config.vh --
# the last real build's -- is left alone) + Gowin's primitive models + the SDRAM model, recover the TMDS symbols from
# the serial pins (sim/tb_top_hd720.v) and check one output frame of the third content frame -- the first one stored
# with the SDRAM ready -- with sim/check_hdmi.py: timing, InfoFrame, and every pixel through the dithered RGB565 store.
#   usage: .\sim\run_hd720_sim.ps1            (Icarus Verilog expected in .tools\iv\mingw64\bin; ~30 minutes)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$py = Join-Path $root '.venv\Scripts\python.exe'; if (-not (Test-Path $py)) { $py = 'python' }
$iv   = Join-Path $root '.tools\iv\mingw64\bin'
$env:PATH = "$iv;$env:PATH"
# Gowin's primitive models: $env:GOWIN_SIMLIB, else the default Gowin EDA V1.9.10 install folder
$simlib = if ($env:GOWIN_SIMLIB) { $env:GOWIN_SIMLIB } else { 'C:\Gowin\Gowin_V1.9.10_x64\IDE\simlib\gw2a\prim_sim.v' }

Push-Location $PSScriptRoot
try {
    New-Item -ItemType Directory -Force hd720_cfg | Out-Null
    "// sim/run_hd720_sim.ps1: the 720p build's configuration (as build.tcl hd720)`n``define HDMI_MODE 1`n``define VIDEO_MODE 2`n``define ELVDS`n``define HD720`n``define FSTORE`n``define SD2X`n``define SD100" |
        Set-Content -Encoding ascii hd720_cfg\build_config.vh
    $srcs = 'top', 'hd_out', 'tmds_encoder', 'video_timing', 'hdmi_tx', 'uart', 'ctrl_regs', 'panel', 'lane_ram', 'cyclic_ca', 'xfade', 'sdram', 'sdram_cdc', 'sdram_fs', 'dep_batch', 'sdram_test', 'sdram_cal', 'sdram_arb', 'seqmul', 'noise_field', 'i2s_rx', 'feedback', 'gp', 'geng', 'audio_tap', 'smooth', 'oglitch', 'attractor', 'nobrain' |
        ForEach-Object { Join-Path $root "src\$_.v" }
    & iverilog.exe -g2012 -o tb_hd720.vvp -I hd720_cfg -I (Join-Path $root 'src') -s tb_top_hd720 tb_top_hd720.v sdram_model.v @srcs $simlib
    if ($LASTEXITCODE) { throw 'compile failed' }
    # a content frame is 2 475 000 symbol periods (two output frames); the third one's second output frame and the
    # vsync before it (with some margin for the start-up)
    $skip = 5900000; $words = 1550000
    "simulating 1280x720p60 ($($skip + $words) symbol periods, recording the last $words)..."
    & vvp.exe -n tb_hd720.vvp "+skip=$skip" "+words=$words" | Select-Object -Last 2
    & $py check_hdmi.py symbols_hd720.txt --w 1280 --h 720 --htotal 1650 --vic 4 --hd720
    exit $LASTEXITCODE
} finally { Pop-Location }
