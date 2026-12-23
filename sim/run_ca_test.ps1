# Fast unit test of the cyclic CA engine (src/cyclic_ca.v) on a 16x12 grid against a Python
# reference, for several rules. Takes a few seconds.   usage: .\sim\run_ca_test.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$env:PATH = "$(Join-Path $root '.tools\iv\mingw64\bin');$env:PATH"
$py = Join-Path $root '.venv\Scripts\python.exe'; if (-not (Test-Path $py)) { $py = 'python' }
Push-Location $PSScriptRoot
try {
    $src = 'lane_ram', 'cyclic_ca', 'video_timing', 'sdram', 'noise_field' | ForEach-Object { Join-Path $root "src\$_.v" }
    & iverilog.exe -g2012 -DNO_GOWIN_PRIMS -o tb_ca.vvp -s tb_ca tb_ca.v sdram_model.v @src
    if ($LASTEXITCODE) { throw 'compile failed' }
    $fail = 0
    # states, threshold, moore, field->threshold depth (8-bit two's complement), field nbhd, radius, variant
    # [, generations: birth upper bound, survival low, survival high]
    foreach ($cfg in @(@(5, 1, 0, 0, 0, 1, 0), @(14, 1, 0, 0, 0, 1, 0), @(4, 2, 1, 0, 0, 1, 0), @(8, 3, 1, 0, 0, 1, 0),
                       @(16, 1, 1, 0, 0, 1, 0), @(5, 2, 1, 120, 0, 1, 0), @(6, 2, 0, 200, 1, 1, 0), @(4, 1, 1, 0, 1, 1, 0),
                       @(8, 5, 1, 0, 0, 3, 0), @(3, 4, 0, 0, 0, 2, 0), @(5, 3, 0, 0, 0, 3, 1), @(6, 6, 1, 0, 0, 2, 1),
                       @(4, 9, 1, 60, 1, 3, 1),
                       @(3, 2, 1, 0, 0, 1, 0, 2, 63, 0), @(4, 2, 1, 0, 0, 1, 0, 2, 3, 5), @(2, 25, 1, 0, 0, 3, 0, 48, 24, 48),
                       @(5, 3, 0, 90, 1, 2, 1, 6, 2, 7))) {
        $gen = if ($cfg.Count -gt 7) { @('+family=1', "+bhi=$($cfg[7])", "+slo=$($cfg[8])", "+shi=$($cfg[9])") } else { @() }
        & vvp.exe -n tb_ca.vvp "+states=$($cfg[0])" "+thresh=$($cfg[1])" "+moore=$($cfg[2])" "+tdepth=$($cfg[3])" "+nbhd=$($cfg[4])" "+radius=$($cfg[5])" "+variant=$($cfg[6])" '+frames=12' @gen | Out-Null
        $out = & $py check_ca.py ca_frames.txt
        $out | Select-Object -First 1; $out | Select-Object -Last 1
        if ($LASTEXITCODE) { $fail = 1 }
    }
    # rule B (2026-12-03): base config as above (no generations) + rule B {source 1 field / 2 picture, family, t, birth hi, survival lo, hi}
    foreach ($cfg in @(@(5, 1, 0, 0, 0, 1, 0, 1, 0, 3, 0, 0, 0, 127), @(6, 2, 1, 0, 0, 1, 0, 2, 0, 1, 0, 0, 0, 0),
                       @(4, 1, 1, 0, 0, 1, 0, 1, 1, 2, 3, 2, 4, 60), @(3, 2, 0, 120, 1, 2, 1, 2, 1, 1, 6, 2, 7, 0),
                       @(5, 2, 1, -80, 0, 1, 0, 2, 1, 3, 4, 2, 6, 0), @(6, 1, 1, 0, 0, 1, 0, 1, 0, 2, 0, 0, 0, 200))) {
        & vvp.exe -n tb_ca.vvp "+states=$($cfg[0])" "+thresh=$($cfg[1])" "+moore=$($cfg[2])" "+tdepth=$($cfg[3] -band 255)" "+nbhd=$($cfg[4])" "+radius=$($cfg[5])" "+variant=$($cfg[6])" '+frames=12' "+rb=$($cfg[7])" "+famb=$($cfg[8])" "+thrb=$($cfg[9])" "+bhib=$($cfg[10])" "+slob=$($cfg[11])" "+shib=$($cfg[12])" "+rbthr=$($cfg[13])" | Out-Null
        $out = & $py check_ca.py ca_frames.txt
        $out | Select-Object -First 1; $out | Select-Object -Last 1
        if ($LASTEXITCODE) { $fail = 1 }
    }
    exit $fail
} finally { Pop-Location }
