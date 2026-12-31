# Unit testbenches: each module's own bench (sim/tb_<name>.v), compiled with Icarus Verilog against all of src/
# and run in a temporary folder. Each bench prints PASS or FAIL; this prints one line per bench and exits non-zero
# if any failed.
#   usage: .\sim\run_unit.ps1                (all)
#          .\sim\run_unit.ps1 smooth xfade   (some: names without tb_)
# Icarus Verilog: .tools\iv\mingw64\bin or the PATH. Gowin's primitive models: $env:GOWIN_SIMLIB, else the default
# Gowin EDA V1.9.10 install folder.
param([Parameter(ValueFromRemainingArguments)][string[]]$Names)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$env:PATH = "$(Join-Path $root '.tools\iv\mingw64\bin');$env:PATH"
$simlib = if ($env:GOWIN_SIMLIB) { $env:GOWIN_SIMLIB } else { 'C:\Gowin\Gowin_V1.9.10_x64\IDE\simlib\gw2a\prim_sim.v' }
# bench -> extra run arguments (tb_noise: +pic checks the picture layer cell by cell)
$benches = [ordered]@{ audio = @(); baud = @(); ctrl = @(); lane = @(); noise = @('+pic'); oglitch = @(); seqmul = @();
                       smooth = @(); stream = @(); tap = @(); xfade = @() }
if ($Names) { $sel = $Names } else { $sel = @($benches.Keys) }
$src = Get-ChildItem (Join-Path $root 'src\*.v') | ForEach-Object FullName
$cfg = Join-Path $PSScriptRoot 'unit_cfg'          # (a build_config.vh for the benches: the HDMI build's)
$tmp = Join-Path ([IO.Path]::GetTempPath()) "nv_unit_$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null
$failed = 0
Push-Location $tmp
try {
    foreach ($n in $sel) {
        if (-not $benches.Contains($n)) { Write-Output "tb_${n}: no such bench"; $failed++; continue }
        $tb = Join-Path $PSScriptRoot "tb_$n.v"
        & iverilog.exe -g2012 -s "tb_$n" -I $cfg -I (Join-Path $root 'src') -o "tb_$n.vvp" $tb (Join-Path $PSScriptRoot 'sdram_model.v') @src $simlib 2>$null
        if ($LASTEXITCODE) { Write-Output "tb_${n}: COMPILE FAILED"; $failed++; continue }
        $out = & vvp.exe -n "tb_$n.vvp" @($benches[$n]) 2>&1 | ForEach-Object { "$_" }
        $verdict = if (($out -match 'PASS') -and -not ($out -match 'FAIL')) { 'PASS' } else { $failed++; 'FAIL' }
        Write-Output ("tb_{0,-8} {1}   {2}" -f $n, $verdict, ($out | Where-Object { $_ -match 'PASS|FAIL|wrong|errors' } | Select-Object -Last 1))
    }
} finally { Pop-Location; Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $tmp }
if ($failed) { Write-Output "$failed failed"; exit 1 } else { Write-Output 'all passed' }
