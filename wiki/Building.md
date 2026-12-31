# Building

There are two things to build:

| | FPGA bitstream | BL616 brain |
|---|---|---|
| HDMI build (1080p30) | `gw_sh build.tcl` | `make CHIP=bl616 BOARD=bl616dk` |
| 720p build (720p60 HDMI) | `gw_sh build.tcl hd720` | `NV_VIDEO=hd720 make CHIP=bl616 BOARD=bl616dk` |
| LCD build | `gw_sh build.tcl lcd` | `NV_VIDEO=lcd make CHIP=bl616 BOARD=bl616dk` |

Use a fresh build directory when you switch the brain from one build to another. A bitstream and a brain of
different builds do not belong together.

Ready-made bitstreams and brain images are attached to each GitHub release. You only need to build if you change
something.

`NV_VIDEO=lcd command` is Unix-shell syntax: it sets the variable for that one command. On Windows, set it
first and clear it afterwards. PowerShell:

    $env:NV_VIDEO = "lcd"
    # ... the command ...
    Remove-Item Env:NV_VIDEO

cmd:

    set NV_VIDEO=lcd
    rem ... the command ...
    set NV_VIDEO=

## FPGA bitstream

**Toolchain:** Gowin EDA V1.9.10 (the free Education edition supports the GW2AR-18). Its batch shell `gw_sh` is
in the install's `IDE\bin` folder (for example `C:\Gowin\Gowin_V1.9.10_x64\IDE\bin`); put that folder on the
`PATH`.

From the repository root:

    # HDMI, 1080p30
    gw_sh build.tcl
    # HDMI, 720p60
    gw_sh build.tcl hd720
    # Sipeed 5" LCD, 800x480
    gw_sh build.tcl lcd

The bitstream lands in `impl/pnr/nanovision.fs`.

**Useful options** (any order, after `build.tcl`):

| Option | Effect |
|---|---|
| `place=N`, `route=N` | another placer / router mode, for when timing misses by a hair |
| `synonly` | synthesis only, for resource figures (`impl/gwsynthesis`) |

The chip is nearly full: the builds use about 80-84 % of the logic, spread over more than 90 % of its slices, and
the 720p build uses every block RAM. After a build, check the place-and-route report
for `ERROR` and the timing report for negative slack. If timing misses, try other `place=` / `route=` values (0-2;
the defaults are 1 and 1, for the 720p build 1 and 2) before changing code.

## Geometry programs and the brain's tables

The geometry programs in `gp/` are assembled into C tables that are compiled into the brain. The Python tools
need Python 3.8 or later (tested with 3.10) and its standard library only.

    # writes firmware/bl616_brain/gp_tables.h
    python tools/gen_gp_tables.py
    # writes firmware/bl616_brain/gp_tables_lcd.h
    NV_VIDEO=lcd python tools/gen_gp_tables.py

The 720p build is composed as the HDMI build and uses its tables.

After changing a program, run the checker. It runs every row x column pair on a model of the engine over
whole frames and checks the clock budget, the hardware ranges, and that amount 0 is the identity:

    python tools/check_gp_progs.py
    NV_VIDEO=lcd python tools/check_gp_progs.py

Then check that it can be replaced, and replace others, without a trace on the screen (every combination takes hours;
`--only NAME` keeps to one program):

    python tools/check_gp_swaps.py --only NAME

Drift tables (`brain_tables.h`) are generated from `tools/drift_table.py` by `python tools/gen_brain_tables.py`.
See [Geometry engine](Geometry-Engine.md) for the program format.

Two Verilog headers are generated too, and only need regenerating if you change what they hold:

    # writes src/avi_infoframe.vh (the HDMI AVI InfoFrame packet)
    python tools/gen_infoframe.py
    # writes src/nobrain_rom.vh (the "brain not running" caption)
    python tools/gen_nobrain.py

## BL616 brain

**Toolchain:** Bouffalo Lab's `bouffalo_sdk` and its RISC-V GCC (`riscv64-unknown-elf`). The release was built
with SDK commit `9e34f621` (2026-11-23) and GCC 14.3.0; other versions may work but are untested. Put the
toolchain's `bin` and the SDK's `tools/make` and `tools/ninja` on the `PATH`, and point `BL_SDK_BASE` at the SDK's
folder (the Makefile otherwise looks in `.tools/bl616/bouffalo_sdk` in the repository).

    cd firmware/bl616_brain
    make CHIP=bl616 BOARD=bl616dk

The image is `build/build_out/nanovision_brain_bl616.bin`, under 100 KB.
For the LCD brain, set `NV_VIDEO=lcd` and build in a fresh build directory (delete `build/` first): CMake reads
the setting only when it configures.

The brain is plain C with no floating-point doubles (the BL616's FPU is single precision), so its unit tests
build with any host C compiler: see the firmware README's *Unit tests on a PC*.

## Tests

The simulations need [Icarus Verilog](https://steveicarus.github.io/iverilog/) (tested with 13.0; the scripts look
in `.tools/iv/mingw64/bin`, then the `PATH`), Gowin's primitive models (the scripts take the path to `prim_sim.v` from `$env:GOWIN_SIMLIB`, else
look in Gowin EDA's default install folder) and, for the checks written in Python, `numpy`. Set up a virtual environment
in the repository root once:

    python -m venv .venv
    .venv\Scripts\pip install -r requirements.txt

The scripts use `.venv\Scripts\python.exe` if it exists, else `python` on the `PATH`. The scripts are PowerShell.
Most take seconds to a few minutes; the program checker takes about 1.5 minutes for a full check and remembers
the pairs that passed, so later runs only check what changed. The whole-design simulations take 20 minutes or
more each. `run_sim.ps1` checks the HDMI build and reads `src/build_config.vh`, which `build.tcl` writes, so run
`gw_sh build.tcl` (or `gw_sh build.tcl synonly`), without `lcd`, once before it.

| Command | What it checks |
|---|---|
| `.\sim\run_unit.ps1` | each small module against its own bench (audio input, sample tap, link, registers, line RAM, noise field, output glitch, multiplier, smoothing, stream, crossfade) |
| `.\sim\run_ca_test.ps1` | the cellular automaton against a Python model, several rules |
| `.\sim\run_attr_test.ps1 [-Family 0..7] [-Lcd]` | the attractor's deposits against a model |
| `.\sim\run_portrait_test.ps1 [-Auto] [-Win]` | the music phase portrait |
| `.\sim\run_fb_test.ps1 [options]` | the compositor with the SDRAM model: every write-back, reduced-flash limits (`-Def SAFE`) |
| `.\sim\run_chain_test.ps1` | the picture layer end to end (automaton, compositor, noise field, SDRAM) |
| `.\sim\run_sdram_test.ps1`, `.\sim\run_cal_ph.ps1` | the SDRAM controller and its phase calibration against the model's timing rules |
| `.\sim\run_panel_test.ps1` | the (planned) panel port |
| `python tools/test_gp.py`, `python tools/test_geng.py` | the geometry processor and engine RTL against `gp_asm.py`'s model |
| `python tools/check_gp_progs.py` (and with `NV_VIDEO=lcd`) | every allowed program pair (above) |
| `python tools/check_gp_swaps.py` (and with `NV_VIDEO=lcd`) | every change of one program while the other shows |
| `.\sim\run_sim.ps1`, `.\sim\run_lcd_sim.ps1` | the whole design: one frame from `top.v` to the HDMI / LCD pins, decoded and checked (`run_sim.ps1` needs the HDMI build to be the one `build.tcl` last configured; `run_lcd_sim.ps1` always checks the LCD) |

Next: [Programming](Programming.md).
