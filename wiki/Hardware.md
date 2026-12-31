# Hardware

## Parts

| Part | Notes |
|---|---|
| Sipeed **Tang Nano 20K** | GW2AR-LV18QN88C8/I7 FPGA, 64 Mbit in-package SDRAM, 27 MHz oscillator, BL616 USB debugger / microcontroller |
| **PCM1808** ADC module | the common blue/purple breakout with a 3.5 mm jack; stereo, 24-bit |
| a display | **HDMI** monitor or TV (1080p30 or 720p60 input), **or** the Sipeed **5" 800x480 RGB LCD** on the board's 40-pin LCD connector |
| USB charger | not a computer's USB port (see below); plugs into the board's own USB-C port or into the optional socket below |
| power-only USB-C socket (optional) | a breakout with 5.1 kΩ CC resistors, plus a Schottky diode, for an enclosed unit (see below) |
| hookup wire | about 9 wires; keep the clock wires short |
| line-level music source | the line or headphone output of a player, mixer or AV receiver |

All builds use the same board and the same ADC wiring. Only the bitstream and the brain image differ
(see [Building](Building.md)).

## Audio ADC (PCM1808)

![PCM1808 wiring](images/adc-wiring.svg)

The PCM1808 runs as an I2S **slave**. The FPGA generates all three clocks from the 74.25 MHz pixel clock, so the
audio is locked to the video. The four signals sit on header **J5**, on the pins that also feed the on-board
MAX98357A amplifier. The FPGA holds that amp in shutdown (pin 51 low), so a speaker left connected stays silent.

| PCM1808 pin | Tang Nano 20K header pin | FPGA pin | Notes |
|---|---|---|---|
| 5V (VCC) | J5 pin 1 | — | analogue supply; 5 V gives the full input range |
| 3.3V (VDD) | J6 pin 19 (or J5 pin 16) | — | digital supply: logic levels match the FPGA's 3.3 V I/O |
| GND | J6 pin 20 (or J5 pins 2, 15) | — | |
| MD0, MD1, FMT | GND | — | slave mode, I2S format |
| SCK / SCKI | J5 pin 4 | 80 | 12.375 MHz (256 fs) |
| BCK | J5 pin 7 | 56 | 3.09 MHz (64 fs) |
| LRC / LRCK | J5 pin 11 | 55 | 48.34 kHz sample rate |
| OUT / DOUT | J5 pin 8 | 54 | FPGA input with a pull-down, so an unplugged ADC reads as silence |

Pin 1 of each header is at the USB-C end of the board: J5 pins 1-2 are +5V and GND. J6 pins 19-20, at the HDMI end,
are 3V3 and GND. The silkscreen prints the FPGA pin number beside each header pin.

**Wiring tips**
- Keep the clock wires under about 15 cm, with a ground wire running alongside.
- If long wires ring (clicks, drop-outs), add a 22-47 Ω series resistor at the Nano end of SCKI and BCK.
- Feed it **line level** (up to about 3 V peak-to-peak). A microphone needs a preamp.
- If the source is a computer's headphone jack, turn its volume up: the signal-to-noise gets better and the
  noise gate (see [Audio analysis](Audio-Analysis.md)) still reads idle hiss as silence.

**Pins chosen so that mistakes stay harmless**
- A microSD card left in the slot: the card's clock (FPGA 83) is held low, so the card never leaves idle, and
  SCKI on its data line only drives an input.
- An LCD panel attached to an HDMI build, or an HDMI monitor attached to an LCD build: the ADC uses none of the
  LCD connector's pins, and none of the HDMI socket's EDID pins (52, 53).
- A resistive-touch panel: its touch pins share FPGA 17-20 with the LEDs. The LEDs are open-drain in every
  build, so they can't drive the touch films against each other.

## Display

- **HDMI build**: any display that accepts 1920x1080 at 30 Hz. The signal is standard CEA-861 timing with an AVI
  InfoFrame, sent through the board's HDMI socket.
- **720p build**: any display that accepts 1280x720 at 60 Hz, which includes the many monitors that refuse 1080p at
  30 Hz (TVs and projectors usually take both). The picture is the HDMI build's, scaled down.
- **LCD build**: the Sipeed 5" 800x480 RGB panel, plugged into the board's 40-pin FPC connector. The picture is computed at 400 x 240 and shown as 2 x 2-pixel cells at about 60 Hz.
  The FPGA switches the backlight on through pin 49.

## Standalone unit: power

![Power-only socket and full-flash jumper](images/power-and-jumper.svg)

The brain runs on the board's BL616. Sipeed's firmware on that chip only starts it when the board powers up
**without a USB host**. On a computer's USB port the BL616 stays a USB debugger, and the picture runs without its
brain.

So power it from a USB charger. A charger in the board's own USB-C port works. For an enclosed unit, where
someone might later plug it into a computer, you can add an optional **power-only USB-C socket** and keep the
board's own port inside the case:

- the socket's CC1 and CC2 pins go to GND through 5.1 kΩ each, so USB-C chargers supply 5 V;
- D+ and D- are not connected;
- VBUS goes through a Schottky diode to J5 pin 1 (+5V), and GND goes to J5 pin 2.

A data cable from a PC into that socket then only powers the unit. The board's own USB-C port stays inside the
case for programming. If that port is plugged into a PC while the socket is powered, the diode stops the PC's
5 V from reaching the charger.

## Full-flash jumper

A standalone unit starts in [reduced-flash mode](Photosensitivity.md). To start without it, fit a wire from
**J6 pin 4** (FPGA 85) to a GND pin (J5 pin 15 or J6 pin 20) **before power-up**. The brain reads the jumper once,
when it starts.

- Open, floating or unsure: reduced-flash mode stays on. The pin has a pull-up, and the FPGA needs 8 frames of the
  same reading before it changes its mind.
- FPGA 85 is a microSD data line that the design does not otherwise use.

## LEDs

| LED | Meaning |
|---|---|
| 0 | PLL locked |
| 1 | heartbeat: toggles every 30 frames |
| 2 | HDMI hot-plug detect (LCD build: always on) |
| 3 | a register write arrived from the brain |
| 4 | cellular automaton running |
| 5 | music beat |

## Control panel (planned)

A hardware control panel is planned but **not implemented yet**. The bitstreams reserve two pins for it, a 3.3 V
serial link at 115200 baud. **These pins are provisional**: they may change when the panel is built, so don't wire
anything permanent to them yet.

| Signal | Header pin | FPGA pin |
|---|---|---|
| panel to board | J6 pin 1 | 73 (input, pull-up) |
| board to panel | J6 pin 2 | 74 (output, idles high) |

These are the only header pins that are free in both the HDMI and the LCD build. Until the panel exists, the
bitstreams ignore pin 73 (the panel receiver is held idle), so nothing on that line can change a setting. Both
pins are also wired to two BL616 GPIOs. In a standalone unit the brain leaves those as inputs, so only the FPGA and the panel drive the
lines. Leave J6 pins 1 and 2 unconnected for now.

## Pins left alone

- 52, 53: the HDMI socket's EDID bus. A monitor would see I2C garbage.
- 13, 71, 72, 75, 76, 86: wired to the BL616 (73 and 74 too, provisionally reserved for the planned control panel).
- 81-84: not on the headers. They only reach the microSD slot, which the design does not use.
- 25-42, 48, 49, 77: the LCD connector (the LCD build drives it; HDMI shares 26 and 33-40 with it).
