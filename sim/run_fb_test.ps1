# Compositor smoke test (sim/tb_fb.v): CA + feedback + SDRAM controller + SDRAM model at 128x64.
# -Turb: turbulence on, every read address checked against the expected sine-flow shift.
# -Filt N: write-back filter strength N (signed), every write-back checked.
# -Meander N / -Storm N / -Speed N: turbulence weather settings (feedback.v turb_meander / turb_storm), with -Turb.
# -Dof N: optics (feedback.v dof), with -Filt to check every write-back.
# -Tru N: Truchet setting N (register 23), every cell's line flag checked against a model.
# -Erode T: thermal erosion with talus T at rate min(|Filt|, 64) instead of blur / sharpen.
# -Def NAME=VAL,...: extra defines (e.g. M7OUT, DRMODE=2, DRSIDE=1, M7=8 for the display reader).
param([switch]$Turb, [int]$Filt = 0, [int]$Erode = -1, [switch]$Dither, [switch]$FbOff, [switch]$Attr, [int]$Zoom = 0, [int]$Rot = 0, [switch]$Big, [switch]$Frozen, [int]$Mirror = 0, [int]$Axis = 5, [int]$M2 = 0, [int]$M3 = 0, [int]$M4 = 0, [int]$M2B = -1, [int]$M3B = -1, [int]$M4B = -1, [int]$Tru = 0, [int]$Meander = 0, [int]$Storm = 0, [int]$Speed = 6, [int]$Dof = 0, [string[]]$Def = @())
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$env:PATH = "$(Join-Path $root '.tools\iv\mingw64\bin');$env:PATH"
Push-Location $PSScriptRoot
try {
    $src = 'sdram', 'sdram_arb', 'seqmul', 'noise_field', 'gp', 'geng', 'feedback', 'attractor', 'lane_ram', 'cyclic_ca', 'video_timing' | ForEach-Object { Join-Path $root "src\$_.v" }
    $vvp = "tb_fb_$PID.vvp"
    $defs = @("-DNO_GOWIN_PRIMS") + @($Def | ForEach-Object { $_ -split "," } | Where-Object { $_ } | ForEach-Object { "-D$_" }) + $(if ($Turb) { @('-DTURB') } else { @() }) + $(if ($Filt) { @("-DFILT=$Filt") } else { @() }) + $(if ($Erode -ge 0) { @("-DERODE=$Erode") } else { @() }) + $(if ($Dither) { @('-DDITHER') } else { @() }) + $(if ($FbOff) { @('-DFBOFF') } else { @() }) + $(if ($Attr) { @('-DATTR') } else { @() }) + $(if ($Zoom) { @("-DZOOM=$Zoom") } else { @() }) + $(if ($Rot) { @("-DROT=$Rot") } else { @() })  + $(if ($Big) { @("-DBIG") } else { @() }) + $(if ($Meander) { @("-DMEANDER=8'd$Meander") } else { @() }) + $(if ($Storm) { @("-DSTORM=8'd$Storm") } else { @() }) + $(if ($Speed -ne 6) { @("-DSPEED=8'd$($Speed -band 255)") } else { @() }) + $(if ($Dof) { @("-DDOF=16'd$Dof") } else { @() }) + $(if ($Tru) { @("-DTRU=13'd$Tru") } else { @() }) + $(if ($Frozen) { @("-DFROZEN") } else { @() }) + $(if ($M2B -ge 0) { @('-DGLIDE', "-DM2B=16'd$M2B", "-DM3B=16'd$($M3B)", "-DM4B=10'd$($M4B)") } else { @() }) + $(if ($Mirror) { @("-DMIRROR=2'd$Mirror", "-DMAXIS=8'd$Axis", "-DM2=16'd$M2", "-DM3=16'd$M3", "-DM4=10'd$M4") } else { @() })
    & iverilog.exe -g2012 @defs -o $vvp tb_fb.v sdram_model.v @src
    if ($LASTEXITCODE) { throw 'compile failed' }
    & vvp.exe -n $vvp | Select-String -Pattern 'frozen|frames|PASS|FAIL|wrong|truchet|reader|flash|yield'
} finally { Remove-Item -ErrorAction SilentlyContinue $vvp; Pop-Location }
