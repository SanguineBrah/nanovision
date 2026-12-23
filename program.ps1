# Program the Tang Nano 20K's FPGA with Gowin's command-line programmer (Windows; elsewhere use openFPGALoader,
# see the wiki's Programming page).
#
#   .\program.ps1                                  load impl\pnr\nanovision.fs into SRAM (lost at power-off)
#   .\program.ps1 -Flash                           write it to the on-board flash (kept across power cycles)
#   .\program.ps1 -Bitstream nanovision_lcd.fs     use another bitstream
#   .\program.ps1 -Programmer <path to programmer_cli.exe>
#
# The programmer is looked for in $env:GOWIN_PROGRAMMER, then in the default Gowin EDA install folders.
param([switch]$Flash, [string]$Bitstream, [string]$Programmer)

$fs = if ($Bitstream) { $Bitstream } else { Join-Path $PSScriptRoot 'impl\pnr\nanovision.fs' }
if (-not (Test-Path $fs)) { Write-Error "Bitstream not found: $fs  (build first: gw_sh build.tcl)"; exit 1 }
$fs = (Resolve-Path $fs).Path

if (-not $Programmer) { $Programmer = $env:GOWIN_PROGRAMMER }
if (-not $Programmer) {
    $Programmer = Get-ChildItem 'C:\Gowin\*\Programmer\bin\programmer_cli.exe' -ErrorAction SilentlyContinue |
                  Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
}
if (-not $Programmer -or -not (Test-Path $Programmer)) {
    Write-Error "programmer_cli.exe not found: pass -Programmer or set GOWIN_PROGRAMMER"; exit 1
}

# Gowin's programmer ships its own Python, which fails if this variable is set
Remove-Item Env:PYTHONIOENCODING -ErrorAction SilentlyContinue

# 2 = SRAM Program; 36 = exFlash Erase,Program thru GAO-Bridge (the Tang Nano 20K's SPI flash)
$op = if ($Flash) { 36 } else { 2 }
& $Programmer --device GW2AR-18C --run $op --fsFile $fs
exit $LASTEXITCODE
