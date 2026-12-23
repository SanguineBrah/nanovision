# sdram_cal.v phase-sweep test (sim/tb_cal_ph.v) for several SDRAM output delays (tAC, ns): each must PASS.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$env:PATH = "$(Join-Path $root '.tools\iv\mingw64\bin');$env:PATH"
Push-Location $PSScriptRoot
try {
    # tAC / tOH pairs: the model's data window is T - tAC + tOH (99 MHz: 7.1 ns at 5.5 / 2.5; 4.1 ns at 7.0 / 1.0, narrower
    # than the half-clock capture steps, as on the HDMI board where no setting passed at the nominal phase)
    foreach ($pair in '4.5/2.5', '5.5/2.5', '6.5/2.5', '6.0/1.0', '6.5/1.0', '7.0/1.0', '7.5/1.0', '7.0/0.5') {
        $tac, $toh = $pair.Split('/')
        & iverilog.exe -g2012 -DNO_GOWIN_PRIMS "-DTAC=$tac" "-DTOH=$toh" -o tb_cal_ph.vvp tb_cal_ph.v sdram_model.v (Join-Path $root 'src\sdram.v') (Join-Path $root 'src\sdram_cal.v')
        if ($LASTEXITCODE) { throw 'compile failed' }
        "== tAC $tac ns, tOH $toh ns"
        & vvp.exe -n tb_cal_ph.vvp | Where-Object { $_ -match '^ok|re-run|jumped|PASS|FAIL' }
    }
} finally { Pop-Location }
