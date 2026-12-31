# Programming the board

A unit needs two images:

1. the **FPGA bitstream**, in the board's SPI flash;
2. the **brain**, in the BL616's flash at address `0x40000`.

Both come from a GitHub release, or from [Building](Building.md). Take the pair for your display; the two must
match:

| Display | Bitstream | Brain | Brain flash layout |
|---|---|---|---|
| HDMI, 1080p30 | `nanovision_hdmi.fs` | `brain_hdmi.bin` | `flash_hdmi.ini` |
| HDMI, 720p60 (monitors that refuse 1080p30) | `nanovision_720p.fs` | `brain_720p.bin` | `flash_720p.ini` |
| Sipeed 5" 800 x 480 LCD | `nanovision_lcd.fs` | `brain_lcd.bin` | `flash_lcd.ini` |

The commands below use the 1080p30 HDMI files; put in the names of your pair.

## 1. FPGA bitstream

Connect the board's own USB-C port to a PC. The BL616 acts as Sipeed's USB-JTAG debugger.

**Windows, with Gowin EDA installed:** `program.ps1` in the repository root wraps Gowin's command-line programmer:

    # write to flash
    .\program.ps1 -Flash -Bitstream nanovision_hdmi.fs
    # load into SRAM
    .\program.ps1 -Bitstream nanovision_hdmi.fs

Without `-Bitstream` it takes your own build, `impl\pnr\nanovision.fs`. It uses `-Programmer <path>` if given,
else `$env:GOWIN_PROGRAMMER`, else the newest `programmer_cli.exe` under `C:\Gowin\`.

**Gowin Programmer** directly:

    # write to flash: kept after power-off
    programmer_cli --device GW2AR-18C --run 36 --fsFile nanovision_hdmi.fs
    # load into SRAM: lost at power-off
    programmer_cli --device GW2AR-18C --run 2 --fsFile nanovision_hdmi.fs

In the GUI, choose the device GW2AR-18C, then *External Flash Mode*, then *exFlash Erase, Program thru GAO-Bridge*.

**openFPGALoader** (Linux, macOS, Windows) works too:

    # flash
    openFPGALoader -b tangnano20k -f nanovision_hdmi.fs
    # SRAM
    openFPGALoader -b tangnano20k nanovision_hdmi.fs

SRAM loads are handy for trying a build. A unit needs the flash write.

## 2. BL616 brain

The BL616 holds two programs:
- Sipeed's debugger firmware at flash `0x0`. **Never overwrite it**: it is signed, and the board can't program the
  FPGA without it.
- the nanovision brain at `0x40000`. The debugger firmware starts it only when the board powers up without a USB
  host.

To flash the brain you need a flash layout file and Bouffalo Lab's command-line flash tool, `BLFlashCommand`.
The release has a layout file for each build (table above). For your own build, use
`firmware/bl616_brain/flash_prog_cfg.ini` in the repository. `BLFlashCommand` comes with the
[`bouffalo_sdk`](https://github.com/bouffalolab/bouffalo_sdk), in `tools/bflb_tools/bouffalo_flash_cube`
(`BLFlashCommand.exe` on Windows, `BLFlashCommand-ubuntu` or `BLFlashCommand-macos` elsewhere).

1. **Enter update mode.** Hold the **UPDATE** button (behind the HDMI connector) while plugging the USB-C cable into
   the PC. The BL616 appears as a "Bouffalo CDC" serial port (USB VID 349B).
2. **Flash only `0x40000`.** Put the brain and its layout file in one folder (for example
   `brain_hdmi.bin` with `flash_hdmi.ini`). Run `BLFlashCommand` from that folder, with the port
   from step 1 (for example `COM5` on Windows, `/dev/ttyACM0` on Linux):

       BLFlashCommand --interface=uart --baudrate=2000000 --port=<port> --chipname=bl616 --config=flash_hdmi.ini

   For the other builds name their layout file. For your own build, run it from `firmware/bl616_brain` with
   `--config=flash_prog_cfg.ini`, which takes the image from `build/build_out`.

   Each layout file writes the brain image at `0x40000` and nothing else. It erases only the image's own range and
   checks the SHA-256 afterwards.
3. Unplug, and plug in again **without** holding UPDATE.

Do not use other BL616 projects' flash layouts that write a bootloader at `0x0`: they replace the debugger.

If flashing fails, unplug the board and start again from step 1. Retrying on the same connection rarely helps.

## 3. Check it

Power the board **from a charger or a power-only socket**, not a PC port (see [Hardware](Hardware.md#standalone-unit-power)).

- The picture appears within a second or two, from the FPGA alone.
- About 12 seconds after power-up the brain starts: the picture begins to wander and change scenes, and LED 3
  flickers with register traffic.
- With music on the ADC, LED 5 follows the beat.

If no brain has written a register 20 seconds after start-up, the FPGA puts a
caption over the picture: **BRAIN NOT RUNNING / POWER FROM A USB CHARGER, / NOT A COMPUTER**. The usual cause is
power from a PC's USB port, which keeps the BL616 a debugger. The caption disappears for good at the brain's
first write.

## Undo

- Brain: erase or overwrite `0x40000`. The debugger at `0x0` is never touched.
- FPGA: write any other bitstream to flash.
