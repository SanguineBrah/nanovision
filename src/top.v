// Tang Nano 20K (GW2AR-LV18QN88C8/I7): generative video on the HDMI connector (mode set by build.tcl).
// Parameters are live-controlled over a UART from the BL616 (115200 8N1 at start-up, then 2 Mbaud; wiki: Register-Map).
// HDMI_MODE 1 = HDMI signalling with AVI InfoFrame (the only setting build.tcl writes), 0 = plain DVI (untested).
`include "build_config.vh"
`default_nettype none      // undeclared signals are errors, not silent 1-bit wires
`ifndef HDMI_MODE
`define HDMI_MODE 1
`endif
`ifndef VIDEO_MODE
`define VIDEO_MODE 0
`endif
module top (
    input  wire       clk27,         // 27 MHz on-board oscillator
`ifdef LCD
    output wire       lcd_dclk,      // the 800 x 480 RGB panel on the LCD connector (lcd_out.v)
    output wire       lcd_hs,
    output wire       lcd_vs,
    output wire       lcd_de,
    output wire       lcd_bl,
    output wire [4:0] lcd_r,
    output wire [5:0] lcd_g,
    output wire [4:0] lcd_b,
`else
    output wire       tmds_clk_p,
    output wire       tmds_clk_n,
    output wire [2:0] tmds_d_p,      // [0]=blue, [1]=green, [2]=red
    output wire [2:0] tmds_d_n,
`endif
    output wire [5:0] led,           // active low
`ifndef LCD
    input  wire       hdmi_hpd,      // hot-plug detect from the sink (via 2.2k)
`endif
    output wire       amp_sd,        // the on-board MAX98357A's SD_MODE (pin 51): low = shut down, its I2S pins carry the ADC
    output wire       sd_clk,        // microSD CLK (pin 83) held low: a card left in the slot stays idle
    input  wire       full_flash_n,  // the full-flash jumper (pin 85, J6 pin 4, wired to GND), pulled up: see below
    input  wire       uart_rx,       // from / to the BL616 debugger's USB serial port
    output wire       uart_tx,
    input  wire       panel_rx,      // external-control port (panel.v; unused in this release), header pins
    output wire       panel_tx,
    // PCM1808 audio ADC (slave mode, I2S), the same wiring in every build: J5 pins 4, 7, 11, 8 (wiki: Hardware)
    output wire       audio_sck,
    output wire       audio_bck,
    output wire       audio_lrck,
    input  wire       audio_dout,
    // in-package SDRAM (GW2AR: 64 Mbit, 2M x 32)
    output wire        O_sdram_clk,
    output wire        O_sdram_cke,
    output wire        O_sdram_cs_n,
    output wire        O_sdram_cas_n,
    output wire        O_sdram_ras_n,
    output wire        O_sdram_wen_n,
    output wire [3:0]  O_sdram_dqm,
    output wire [10:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    inout  wire [31:0] IO_sdram_dq
);
    // ---------------- Video mode ----------------
    // VIDEO_MODE 2 = 1920x1080p30 (74.25 MHz pixel clock) and 4 (below) are the supported modes: build.tcl writes
    // only these. 0 = 1280x720p60, 1 = 1280x720p50 and 3 = 640x480p60 (25.2 MHz) are older, untested remnants.
    //            4 = the LCD (build.tcl lcd): 800 x 480 composed over 1080p's whole frame at 74.25 MHz -- 3960-clock
    //                lines, 625 a frame (= 2200 x 1125, ~30 Hz content; a 2 x 2 grid row gets 1.8x a
    //                2200-clock line's time); lcd_out.v stores each frame and shows it twice on its own panel timing (~60 Hz)
    //            (build.tcl hd720: mode 2 composed as the HDMI build; hd_out.v stores each frame scaled to 1280 x 720
    //                and sends it twice as standard 720p60 -- VIC 4, 1650 x 750, the same pixel clock)
    localparam VM       = `VIDEO_MODE;
    localparam H_ACTIVE = (VM == 4) ? 800 : (VM == 3) ? 640 : (VM == 2) ? 1920 : 1280;
    // NTSC_RATE (untested; build.tcl never sets it): the 1000/1001 'NTSC' frame rates (59.94 / 29.97 Hz).
    // 720p and 1080p use an exact 74.25/1.001 MHz pixel clock from two cascaded PLLs (standard timing);
    // 640x480 lengthens each line by one pixel instead.
`ifdef NTSC_RATE
    localparam NTSC = 1;
    localparam H_FP_EXTRA = (VM == 3) ? 1 : 0;
`else
    localparam NTSC = 0;
    localparam H_FP_EXTRA = 0;
`endif
    localparam H_FP     = ((VM == 4) ? 2968 : (VM == 3) ? 16  : (VM == 2) ? 88   : (VM == 1) ? 440 : 110) + H_FP_EXTRA;
    localparam H_SYNC   = (VM == 3) ? 96  : (VM == 2 || VM == 4) ? 44   : 40;
    localparam H_BP     = (VM == 3) ? 48  : (VM == 2 || VM == 4) ? 148  : 220;
    localparam V_ACTIVE = (VM == 3 || VM == 4) ? 480 : (VM == 2) ? 1080 : 720;
    // CELL_LOG2: the picture's cells are 2^CELL_LOG2 pixels square -- 2 (4 x 4) on HDMI, 1 (2 x 2) on the LCD
    // (`define CELL2, build.tcl writes it with lcd)
`ifdef CELL2
    localparam CELL_LOG2 = 1;
`else
    localparam CELL_LOG2 = 2;
`endif
    // V_SHIFT: move lines of vertical blanking from the back porch to the front porch (same total), and
    // V_SYNC_W the vsync width (build.tcl vshift=N vsync=W): a workaround for sinks that cut the last lines of
    // the picture. Default (and the only one build.tcl writes): standard CEA-861 timing.
`ifdef STD_TIMING
    localparam V_SH     = 0;
`elsif V_SHIFT
    localparam V_SH     = `V_SHIFT;
`else
    localparam V_SH     = 0;
`endif
    // (the LCD: 625 lines of 3960 clocks, 1080p's frame length -- the content steps at the HDMI build's ~30 a second;
    //  lcd_out.v shows each content frame twice from the SDRAM, so the panel refreshes at ~60 Hz: at 30 it flickers)
    localparam V_FP     = ((VM == 4) ? 117 : (VM == 3) ? 10  : (VM == 2) ? 4    : 5) + V_SH;
    localparam V_SYNC0  = (VM == 3) ? 2   : 5;
`ifdef STD_TIMING
    localparam V_SYNC   = V_SYNC0;
`elsif V_SYNC_W
    localparam V_SYNC   = `V_SYNC_W;
`else
    localparam V_SYNC   = V_SYNC0;
`endif
    localparam V_BP     = ((VM == 4) ? 23 : (VM == 3) ? 33  : (VM == 2) ? 36   : 20) + V_SYNC0 - V_SYNC - V_SH;
    localparam SYNC_POL = (VM == 3) ? 1'b0 : 1'b1;            // 640x480 uses negative syncs
    localparam VIC      = (VM == 3) ? 1 : (VM == 2) ? 34 : (VM == 1) ? 19 : 4;
    localparam H_TOTAL  = H_ACTIVE + H_FP + H_SYNC + H_BP;
    localparam V_TOTAL  = V_ACTIVE + V_FP + V_SYNC + V_BP;

    // PLL: serial clock = 27 MHz * (FBDIV+1) / (IDIV+1); VCO = serial * ODIV
    //   74.25 MHz modes: 27 * 55 / 4 = 371.25 MHz, VCO 742.5 MHz
    //   640x480:         27 * 14 / 3 = 126 MHz,    VCO 1008 MHz
    localparam PLL_IDIV  = (VM == 3) ? 2  : 3;
    localparam PLL_FBDIV = (VM == 3) ? 13 : 54;
    localparam PLL_ODIV  = (VM == 3) ? 8  : 2;
    localparam CASCADE   = NTSC && (VM != 3) && (VM != 1);       // 720p59.94 / 1080p29.97
    localparam CLK_HZ    = (VM == 3) ? 25200000 : CASCADE ? 74175824 : 74250000;
    // ---------------- Clocks ----------------
    // Serial clock = 5x pixel clock (OSER10 is DDR, so 10 bits per pixel clock)
    wire clk_ser, pll_lock, pll_in;
    wire lock0;
    generate if (CASCADE) begin : g_pre
        // first PLL: 27 MHz * 50 / 7 = 192.857 MHz (VCO 771.4 MHz); the second makes
        // 192.857 * 25 / 13 = 370.879 MHz = 5 x 74.1758 MHz (= 74.25 / 1.001)
        rPLL #(
            .FCLKIN("27"), .DEVICE("GW2AR-18C"),
            .DYN_IDIV_SEL("false"), .IDIV_SEL(6),
            .DYN_FBDIV_SEL("false"), .FBDIV_SEL(49),
            .DYN_ODIV_SEL("false"), .ODIV_SEL(4),
            .PSDA_SEL("0000"), .DYN_DA_EN("true"), .DUTYDA_SEL("1000"),
            .CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1),
            .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
            .CLKFB_SEL("internal"),
            .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"), .CLKOUTD_BYPASS("false"),
            .DYN_SDIV_SEL(2), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT")
        ) u_pll0 (
            .CLKOUT(pll_in), .LOCK(lock0),
            .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(),
            .RESET(1'b0), .RESET_P(1'b0),
            .CLKIN(clk27), .CLKFB(1'b0),
            .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0),
            .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
        );
    end else begin : g_nopre
        assign pll_in = clk27;
        assign lock0 = 1'b1;
    end endgenerate
    localparam PLL_FCLKIN = CASCADE ? "192.857" : "27";
    localparam PLL_IDIV2  = CASCADE ? 12 : PLL_IDIV;
    localparam PLL_FBDIV2 = CASCADE ? 24 : PLL_FBDIV;
    wire lock1;
    assign pll_lock = lock0 & lock1;
    rPLL #(
        .FCLKIN(PLL_FCLKIN),
        .DEVICE("GW2AR-18C"),
        .DYN_IDIV_SEL("false"), .IDIV_SEL(PLL_IDIV2),
        .DYN_FBDIV_SEL("false"), .FBDIV_SEL(PLL_FBDIV2),
        .DYN_ODIV_SEL("false"), .ODIV_SEL(PLL_ODIV),
        .PSDA_SEL("0000"), .DYN_DA_EN("true"), .DUTYDA_SEL("1000"),
        .CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1),
        .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
        .CLKFB_SEL("internal"),
        .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"), .CLKOUTD_BYPASS("false"),
        .DYN_SDIV_SEL(2), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT")
    ) u_pll (
        .CLKOUT(clk_ser), .LOCK(lock1),
        .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(),
        .RESET(!lock0), .RESET_P(1'b0),
        .CLKIN(pll_in), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0),
        .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
    );

    // Pixel clock = serial / 5
    wire clk_pix;
    CLKDIV #(.DIV_MODE("5"), .GSREN("false")) u_div (
        .CLKOUT(clk_pix), .HCLKIN(clk_ser), .RESETN(pll_lock), .CALIB(1'b0)
    );

    // Reset held until the PLL locks plus a short delay
    reg [7:0] rst_cnt = 8'd0;
    always @(posedge clk_pix or negedge pll_lock) begin
        if (!pll_lock)          rst_cnt <= 8'd0;
        else if (!rst_cnt[7])   rst_cnt <= rst_cnt + 1'b1;
    end
    wire rst = ~rst_cnt[7];
`ifdef SD2X
    // SDRAM clock (build.tcl sd2x): its own PLL, 99 MHz with sd100 (the default build), else 27 MHz x 5 = 135 MHz
    // (VCO 540 MHz) -- unrelated in phase to the pixel clock: the controller sits behind sdram_cdc.v's FIFOs
    wire clk_sd, lock_sd;
    // the SDRAM's clock pin runs from CLKOUTP, whose phase calibration sweeps (sdram_cal.v): CL 2's read window at
    // 99 MHz is narrower than the half-clock capture steps (boards differ: some pass two settings, some none)
    wire clk_sd_p;
    wire [3:0] sd_ph;
    rPLL #(
        .FCLKIN("27"), .DEVICE("GW2AR-18C"),
`ifdef SD100
        // (build.tcl sd100: 27 MHz x 11 / 3 = 99 MHz, VCO 792 MHz -- at 135 MHz no capture setting reliably catches
        //  the narrow read window; at ~100 MHz CL 2 keeps most of the gain on row misses)
        .DYN_IDIV_SEL("false"), .IDIV_SEL(2),
        .DYN_FBDIV_SEL("false"), .FBDIV_SEL(10),
        .DYN_ODIV_SEL("false"), .ODIV_SEL(8),
`else
        .DYN_IDIV_SEL("false"), .IDIV_SEL(0),
        .DYN_FBDIV_SEL("false"), .FBDIV_SEL(4),
        .DYN_ODIV_SEL("false"), .ODIV_SEL(4),
`endif
        .PSDA_SEL("0000"), .DYN_DA_EN("true"), .DUTYDA_SEL("1000"),
        .CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1),
        .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
        .CLKFB_SEL("internal"),
        .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"), .CLKOUTD_BYPASS("false"),
        .DYN_SDIV_SEL(2), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT")
    ) u_pll_sd (
        .CLKOUT(clk_sd), .LOCK(lock_sd),
        .CLKOUTP(clk_sd_p), .CLKOUTD(), .CLKOUTD3(),
        .RESET(1'b0), .RESET_P(1'b0),
        .CLKIN(clk27), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0),
        .PSDA(sd_ph), .DUTYDA(sd_ph + 4'd8), .FDLY(4'b0)    // (DUTYDA: the falling edge's position: 50 % duty)
    );
    reg [7:0] rst_sd_cnt = 8'd0;
    // held in reset until the PLL first locks, then never again: calibration's phase steps (PSDA) may drop LOCK
    // for a moment, and a controller reset mid-transfer would lose the requests in flight -- sdram_cdc.v's credits
    // would never come back and the bus would hang
    reg [1:0] lock_sq = 2'b00;
    always @(posedge clk_sd) begin
        lock_sq <= {lock_sq[0], lock_sd};
        if (!rst_sd_cnt[7]) rst_sd_cnt <= lock_sq[1] ? rst_sd_cnt + 1'b1 : 8'd0;
    end
    wire rst_sd = ~rst_sd_cnt[7];
`endif

    // ---------------- Video ----------------
    wire [11:0] x, y;
    wire de0, hs0, vs0, fs0;
    video_timing #(
        .H_ACTIVE(H_ACTIVE), .H_FP(H_FP), .H_SYNC(H_SYNC), .H_BP(H_BP),
        .V_ACTIVE(V_ACTIVE), .V_FP(V_FP), .V_SYNC(V_SYNC), .V_BP(V_BP),
        .H_POL(SYNC_POL), .V_POL(SYNC_POL)
    ) u_timing (
        .clk(clk_pix), .rst(rst),
        .x(x), .y(y), .de(de0), .hsync(hs0), .vsync(vs0), .frame_start(fs0)
    );

    // ---------------- Control registers (UART) ----------------
    // Register map (16-bit; wiki: Register-Map)
    localparam R_CTRL = 0, R_RESEED = 1, R_STATES = 2, R_THRESH = 3, R_DIV = 4, R_NOISE = 5,
               R_GOV = 6, R_GOV_LO = 7, R_GOV_HI = 8, R_GOV_RATE = 9, R_SDRAM = 10,
               R_FB = 11, R_FB_MIX = 12, R_FB_DECAY = 13, R_FB_ZOOM = 14, R_FB_ROT = 15,
               R_FB_TX = 27, R_FB_TY = 28,   // (+ [15:8] turbulence meander / storm, feedback.v)
               R_FB_SHIFT = 29, R_FB_CX = 30, R_FB_CY = 31,
               R_PSTEP = 16, R_POFF = 17, R_PSPEED = 18, R_PFREQ = 19, R_PPH_R = 20, R_PPH_G = 21, R_PPH_B = 22,
               R_LOR = 24, R_LFO1 = 25, R_LFO2 = 26,
               R_ROUTE = 32,    // 32..45: modulation route per target (the brain's modulation; tools/regfields.py)
               R_NF_W = 46,     // 46..50: noise field layer weights (64, 32, 16, 8 cells, white)
               R_NF_DRIFT = 51, R_NF_CTRL = 52, R_NF_GATE = 53, R_NF_TDEPTH = 54,
               R_NF_MDEPTH = 55, R_NF_DDEPTH = 56,
               R_AUDIO = 57,    // [0] auto gain, [7:4] fixed gain, [9:8] beat sensitivity, [15:10] noise gate
               R_NBHD = 58;     // [1:0] radius 1..3, [3:2] shape (0 VN, 1 Moore, 2 cross, 3 circle)
    localparam R_FGOV = 59,     // feedback structure governor: [0] enable, [7:4] rate, [15:8] max level
               R_FGOV2 = 60,    //  [7:0] min contrast (fraction of the automaton's, /256), [15:8] roughness margin (/128)
               R_DRIFT = 61,    // drift (the brain's): [0] on, [5:1] groups, [6] auto (on without a host), [10:8] speed, [15:12] jumps
               R_PIC = 62,      // picture layer of the noise field: [7:0] weight (modulation target 14)
               R_PIC_CTRL = 64, //  [1:0] what: 0 brightness, 1 red, 2 green, 3 blue; [2] inverted
               R_GP_ADDR = 63,  // the geometry engine's program port: address (geng.v decodes 63 / 81 / 82)
               R_ATTR = 65,     // strange attractor (attractor.v): [7:0] light per point (0 = off), [15:8] points / 256 per frame
               R_ROUTE2 = 66,   // 66, 67: modulation routes for targets 14 (picture weight), 15 (output glitch amount)
               R_SAFE = 68,     // reduced-flash mode: [0] on, [1] auto (on until a host writes R_SAFE, then whenever no host
                                //  has talked for 10 s), [3:2] chroma boost, [5:4] pull
               R_GLITCH = 69,   // glitch (feedback.v): [7:0] amount, [9:8] band length, [15:12] what: address, data,
                                //  (timing: unused), slip; [11:10] unused
               R_GLITCH2 = 70,  //  [7:0] column XOR, [15:8] row XOR
               R_GLITCH3 = 71,  //  [2:0] address crush, [5:3] data crush, [7:6] channel rotation, [15:8] data XOR
               R_ROUTE3 = 72,   // modulation route for target 16 (glitch amount)
               R_TURB = 73,     // turbulence (feedback.v): [7:0] amplitude, [15:8] scale (wavenumber)
               R_TURB2 = 74,    //  [7:0] phase speed; [15:8] write-back filter (signed: + blur, - sharpen)
               R_ROUTE4 = 75,   // modulation route for target 17 (turbulence strength)
               R_ROUTE5 = 76,   // modulation route for target 18 (write-back filter)
               R_ATTR_AB = 79,  //  attractor map parameters a [7:0], b [15:8] (signed)
               R_ATTR_CD = 80,  //  c [7:0], d [15:8]
               R_GP_LO = 81,    //  the program port's data, low 16 bits
               R_GP_HI = 82,    //  high 16 bits: writing it stores {82, 81} and advances the address
               R_OGL = 83,      // output glitch (oglitch.v): [7:0] amount, [9:8] band length, [13:10] kinds (slip, hold, colour, pixel), [15:14] trigger
               R_OGL2 = 84,     //  [2:0] colour crush, [5:3] pixel size, [7:6] channel rotation, [15:8] colour XOR
               R_ATTR_M = 85,   // attractor motion: [2:0] depth of the Lorenz x / y / z, LFO1 offsets on a / b / c / d; [3] portrait short window (the brain's steering); [4] attractor family bit 2 (4: mandala)
               R_CAF = 86,      // automaton family: [6] 0 cyclic / 1 generations, [5:0] birth upper bound (lower = threshold)
               R_CAG = 87,      // generations survival range: [5:0] lowest, [13:8] highest alive-neighbour count
               R_ERODE = 88,    // write-back filter: [7:0] talus, [8] thermal erosion instead of blur / sharpen
               R_OSC   = 77,    // coupled oscillators (brain side, sources 29..31): [3:0] speed, [7:4] spread, [11:8] coupling, [12] beat kick
               R_TRU   = 23,    // Truchet tiles (feedback.v): [1:0] style, [3:2] tile, [5:4] width, [7:6] pattern bit, [8] checkerboard (else hashed), [10:9] off-line fade, [12:11] pattern source
               R_FORM  = 89,    // forms: [1:0] attractor map family, [2] music phase portrait, [3] its delay / gain by a / b (else from the music), [7:6] its low-pass; [5:4] mirror, [15:8] its axis (2-cell steps): read only by the brain's geometry director
               // R_MIRROR, R_MIRROR3, R_MIRROR4: mirror shape, read only by the brain's geometry director
               R_MIRROR = 90,   // [5:0] repeat strip (16 px), [8:6] tilt, [9] its direction, [12:10] wave, [15:13] wave frequency
               R_MIRROR3 = 78,  // mirror fold phase: [3:0] wave amplitude, [6:4] period, [8:7] shape, [12:9] scroll, [15:13] base
               R_MIRROR4 = 91;  // mirror: [4:0] source shift (signed, 16 px), [6:5] tint kind, [9:7] tint amount (tint: read by nothing)
    // (R_NF_CTRL [9:8]: what drives the local feedback mix / decay: 0 noise field, 1 the feedback
    //  pixel's brightness, 2 the CA state)
    // (R_DRIFT [7]: music drives drift)
               // second automaton rule, in regions: where the field (or, src, the previous picture)
               // is above R_PICTHR, cells follow rule B instead
    localparam R_RULEB  = 92,   //  [0] on, [1] regions from the picture (else the field), [2] family, [8:3] threshold / birth lo, [14:9] birth hi
               R_RULEB2 = 93,   //  [5:0] survival lo, [11:6] survival hi
               R_PICTHR = 94,   //  [7:0] rule B regions: field / picture above this
               R_LOCAL  = 95;   //  local blend: [0] on, [3:1] mode where the mask is set, [5:4] mask source (0 field, 1 picture, 2 CA), [13:6] threshold
    // geometry-director fields, read only by the brain (the FPGA ignores them): R_FB_CY [9:8] family (0 plain,
    // 1 water, 2 floor, 3 drum / tiles), [10] side, [15:11] camera speed (signed); R_LOR [11:4] axis, [13:12] depth;
    // R_PIC_CTRL [3] corridor, [5:4] ripple, [7:6] ripple length, [8] dark reflection, [9] drum (0) or tiles (1),
    // [11:10] music camera, [15:12] drum travel. (Addresses 96 and up are not registers.)
    localparam NREGS = 96;
    // cost probes: `define PROBE_NO_<X> ties feature X off so synthesis removes it; only for measuring what each
    // feature costs -- never in a real build..
`ifdef PROBE_NO_PIC
    localparam P_PIC = 0;
`else
    localparam P_PIC = 1;
`endif
`ifdef PROBE_NO_ATTR
    localparam P_ATTR = 0;
`else
    localparam P_ATTR = 1;
`endif
`ifdef PROBE_NO_OGLITCH
    localparam P_OGLITCH = 0;
`else
    localparam P_OGLITCH = 1;
`endif
`ifdef PROBE_NO_SMOOTH
    localparam P_SMOOTH = 0;
`else
    localparam P_SMOOTH = 1;
`endif
`ifdef PROBE_NO_TURB
    localparam P_TURB = 0;
`else
    localparam P_TURB = 1;
`endif
`ifdef PROBE_NO_FILTER
    localparam P_FILTER = 0;
`else
    localparam P_FILTER = 1;
`endif
`ifdef PROBE_NO_TRUCHET
    localparam P_TRU = 0;
`else
    localparam P_TRU = 1;
`endif
`ifdef PROBE_NO_AUDIO
    localparam P_AUDIO = 0;
`else
    localparam P_AUDIO = 1;
`endif
`ifdef PROBE_NO_SAFE
    localparam P_SAFE = 0;
`else
    localparam P_SAFE = 1;
`endif
`ifdef PROBE_NO_PORTRAIT
    localparam P_PORTRAIT = 0;
`else
    localparam P_PORTRAIT = 1;
`endif
`ifdef PROBE_NO_MEMGLITCH
`define NO_MEMGLITCH
`endif
    // bits each register has in the fabric (ctrl_regs.v: the others are constant 0 to the logic and cost no
    // flip-flops; host reads still return all 16 bits from the read-back RAM). Generated by tools/regmask.py from
    // the rg[...] uses: fields only the brain reads (the geometry director's) have no bits here
    localparam [16*NREGS-1:0] REG_MASK = {16'h3fff, 16'h00ff, 16'h0fff, 16'h7fff, 16'h0000, 16'h0000, 16'h00cf, 16'h01ff, 16'h3f3f, 16'h007f, 16'h0018, 16'hffff, 16'hffff, 16'h0000, 16'h0000, 16'hffff, 16'hffff, 16'h0000, 16'h0000, 16'h0000, 16'h0000, 16'hffff, 16'hffff, 16'h0000, 16'hffff, 16'hffff, 16'hf3ff, 16'h003f, 16'h0000, 16'h0000, 16'hffff, 16'h0007, 16'h0000, 16'h00ff, 16'h0000, 16'hffff, 16'hfff1, 16'h000f, 16'h0000, 16'h00ff, 16'h00ff, 16'h00ff, 16'h00ff, 16'h03ff, 16'h00ff, 16'h00ff, 16'h00ff, 16'h00ff, 16'h00ff, 16'h00ff, 16'h0000, 16'h0000, 16'h0000, 16'h0000, 16'h0000, 16'h0000, 16'h0000, 16'h0000, 16'h0000, 16'h0000, 16'h0000, 16'h0000, 16'h0000, 16'h0000, 16'h00ff, 16'hffff, 16'hffff, 16'hffff, 16'hffff, 16'h0000, 16'h0000, 16'h0000, 16'h1fff, 16'h00ff, 16'h00ff, 16'h00ff, 16'h0fff, 16'h00ff, 16'h00ff, 16'h00ff, 16'h00ff, 16'h00ff, 16'hffff, 16'hffff, 16'h0f7f, 16'h003f, 16'h0000, 16'h0000, 16'h0000, 16'h0000, 16'hffff, 16'h01ff, 16'h003f, 16'h001f, 16'h0000, 16'h0001};
    function [16*NREGS-1:0] reg_defaults;
        input dummy;
        begin
            reg_defaults = 0;
            reg_defaults[R_CTRL*16   +: 16] = 16'h0001;   // run
            reg_defaults[R_STATES*16 +: 16] = 16'd14;
            reg_defaults[R_THRESH*16 +: 16] = 16'd1;
            reg_defaults[R_PSTEP*16  +: 16] = 16'd18;
            reg_defaults[R_PSPEED*16 +: 16] = 16'd1;
            reg_defaults[R_PFREQ*16  +: 16] = 16'h0111;
            reg_defaults[R_PPH_G*16  +: 16] = 16'd85;
            reg_defaults[R_PPH_B*16  +: 16] = 16'd170;
            reg_defaults[R_SDRAM*16  +: 16] = 16'h0025;    // auto calibration on; manual capture 5 (IDDR rising, 3 clocks)
            reg_defaults[R_GOV*16    +: 16] = 16'd1;       // governor on
            reg_defaults[R_FORM*16   +: 16] = 16'h7800;    // mirror axis at the centre (mirror off)
            reg_defaults[R_OSC*16    +: 16] = 16'h0664;    // oscillators: period ~12 s, spread 6, coupling 6
            reg_defaults[R_GOV_LO*16 +: 16] = 16'd20;      // keep >= 20*128 cells (2 %) changing
            reg_defaults[R_GOV_HI*16 +: 16] = 16'd1013;    // no upper limit
            reg_defaults[R_GOV_RATE*16 +: 16] = 16'd16;
            reg_defaults[R_LOR*16    +: 16] = 16'd2;       // Lorenz steps per frame
            reg_defaults[R_LFO1*16   +: 16] = 16'd200;
            reg_defaults[R_LFO2*16   +: 16] = 16'd77;
            reg_defaults[(R_ROUTE+0)*16 +: 16] = 16'h4001; // pal_offset  <- Lorenz x, depth 64
            reg_defaults[(R_ROUTE+3)*16 +: 16] = 16'h3003; // pal_phase_g <- Lorenz z, depth 48
            reg_defaults[(R_NF_W+0)*16 +: 16] = 16'd96;    // noise field: mostly coarse
            reg_defaults[(R_NF_W+1)*16 +: 16] = 16'd64;
            reg_defaults[(R_NF_W+2)*16 +: 16] = 16'd32;
            reg_defaults[(R_NF_W+3)*16 +: 16] = 16'd16;
            reg_defaults[R_NF_DRIFT*16 +: 16] = 16'd40;
            reg_defaults[R_NBHD*16     +: 16] = 16'h0001;  // von Neumann, radius 1
            reg_defaults[R_FGOV*16     +: 16] = 16'hA021;  // on, rate 2, max 160
            reg_defaults[R_FGOV2*16    +: 16] = 16'h1040;
            reg_defaults[R_DRIFT*16    +: 16] = 16'h5DFE;  // auto, all groups incl. glitch, music, speed 5, a jump every 5 x 64 frames (~11 s; longer looks stuck)
            reg_defaults[R_PIC*16      +: 16] = 16'h0000;  // picture not in the field (drift brings it in)
            reg_defaults[R_PIC_CTRL*16 +: 16] = 16'h0000;  // brightness
            reg_defaults[R_ATTR*16     +: 16] = 16'hC800;  // attractor off (drift brings it in), 51200 points
            reg_defaults[R_ATTR_AB*16  +: 16] = 16'hB34D;  // a 77, b -77
            reg_defaults[R_ATTR_CD*16  +: 16] = 16'hD633;  // c 51, d -42
            reg_defaults[R_ATTR_M*16   +: 16] = 16'd3;     // attractor motion: moderate
            reg_defaults[R_SAFE*16     +: 16] = 16'h0002;  // reduced flash whenever standalone
            reg_defaults[R_AUDIO*16    +: 16] = 16'h4101;  // AGC on, beat sensitivity 1, gate 16 (~-30 dBFS)
            reg_defaults[R_FB*16       +: 16] = 16'h0050;  // feedback off, mode 0 (mix), sub-cell dither on, bilinear output
            reg_defaults[R_FB_MIX*16   +: 16] = 16'd200;
            reg_defaults[R_FB_DECAY*16 +: 16] = 16'd250;
            reg_defaults[R_FB_ZOOM*16  +: 16] = 16'hFFF8;  // -8: slight zoom in
            reg_defaults[R_FB_ROT*16   +: 16] = 16'd6;
            reg_defaults[R_TURB*16     +: 16] = 16'h1800;  // turbulence off; scale 24 (~170-cell waves)
            reg_defaults[R_TURB2*16    +: 16] = 16'd6;     //  phase speed 6
            // the power-on look (defaults_look.vh) overrides the look registers above
`include "defaults_look.vh"
        end
    endfunction

    wire [16*NREGS-1:0] regs;
    wire        wr_stb;
    wire [7:0]  wr_addr;
    wire [16:0] ca_activity;
    wire [15:0] ca_gen;
    wire [15:0] at_points, ph_agents, fb_overruns;   // attractor / engine word (0x9E) / compositor (status)
    wire        fb_slot_miss, ca_slot_miss;
    wire [15:0] gp_stat;                              // the geometry engine (feedback.v): status 0x9E
    // status fields with no source in the FPGA (the brain runs drift, modulation, the governor and the
    // music analysis): they read 0, so the status layout stays put
    wire        drift_on = 1'b0;
    wire [15:0] gov_level = 16'd0;
    wire [2:0]  gov_toff = 3'd0;
    wire [31:0] mod_src = 32'd0;
    wire [3:0]  mu_sections = 4'd0;
    wire [3:0]  mu_lock = 4'd0;
    wire [7:0]  mu_ramp = 8'd0;
    wire [7:0]  mu_wave = 8'd0;
    wire [7:0]  mu_novelty = 8'd0;
    wire [7:0]  mu_energy = 8'd0;
    wire [11:0] mu_period = 12'd0;
    // ---------------- Audio (PCM1808 over I2S): signals (instances below the registers) ----------------
    wire signed [23:0] au_l, au_r;
    wire        au_valid, au_present;
    wire [7:0]  au_level, au_bass, au_mid, au_treble, au_beat;
    wire [11:0] sm_avail;                                // sample stream to the brain
    wire [15:0] sm_q;
    wire [7:0]  sm_drops;
    wire        sm_pop;

    // (read-capture calibration, below: declared here for the status word)
    wire        cal_busy, cal_ok, cal_req, cal_we;
    wire [2:0]  cal_best, cal_try;
    wire [7:0]  cal_pass;
    wire [3:0]  cal_ph;                                  // the SDRAM clock's phase (SD2X; status 0xA2)
    wire [3:0]  cal_wrun, cal_wst;                       //  and the chosen setting's run of passing phases (length, first)
    wire        cal_own, sd_idle;                        // calibration has the bus (after its drain); no read in flight
    wire [127:0] mt_errors;
    wire [15:0]  mt_passes;
    wire         sd_init;
    wire        host_rx;
    wire [35*16-1:0] status_w;                           // (assigned at the end: everything declared by then)
    // external-control port (panel.v, unused in this release): straight writes, a queue to the brain (status
    // 0xA0 / 0xA1, reading 0xA1 pops) and a mailbox the brain fills (host writes to 0x70..0x7F)
    wire        pw_en, pw_ack, rd_stb, pn_present;
    wire [6:0]  pw_addr;
    wire [15:0] pw_data, wr_data, pq_head, pq_data;
    wire [7:0]  rd_addr;
    // slow timeouts count video frames (fs0), not clocks: each is the number of frames that makes
    // the time at least the nominal one (+1: the first frame is partial), so it is never shorter
    // and at most ~2 frames longer
    localparam integer FRAME_CLKS = H_TOTAL * V_TOTAL;
    localparam integer F_QUIET    = (CLK_HZ * 2 + FRAME_CLKS - 1) / FRAME_CLKS + 1;        // 2 s: link back to 115200
    localparam integer F_PRESENT  = (CLK_HZ + CLK_HZ / 2 + FRAME_CLKS - 1) / FRAME_CLKS + 1;   // 1.5 s: external controller gone
    localparam integer F_HOST     = (CLK_HZ * 10 + FRAME_CLKS - 1) / FRAME_CLKS + 1;       // 10 s: standalone
    localparam integer F_RXLED    = (4194304 + FRAME_CLKS - 1) / FRAME_CLKS;              // ~56 ms LED stretch
    wire        f_tick = fs0 && !rst;                     // (frame_start is high throughout reset)
    // per-row deadline misses last frame, saturating at 63 (status 0x85 [8:3] the compositor's rows
    //  skipped, [14:9] the CA's jobs lost): both engines take one job a grid row; a late one drops a row silently
    reg  [5:0]  fb_miss_c = 6'd0, ca_miss_c = 6'd0, fb_miss = 6'd0, ca_miss = 6'd0;
    always @(posedge clk_pix) begin
        if (f_tick) begin
            fb_miss <= fb_miss_c; ca_miss <= ca_miss_c; fb_miss_c <= 6'd0; ca_miss_c <= 6'd0;
        end else begin
            if (fb_slot_miss && fb_miss_c != 6'd63) fb_miss_c <= fb_miss_c + 1'b1;
            if (ca_slot_miss && ca_miss_c != 6'd63) ca_miss_c <= ca_miss_c + 1'b1;
        end
    end
    // The control panel is planned, not in this release: its input is held idle, so nothing on J6 pin 1 can write
    // a register (reduced-flash mode, the SDRAM settings) or queue a command
    localparam P_PANEL = 0;
    panel #(.CLK_HZ(CLK_HZ), .BAUD(115200), .NREGS(NREGS), .PRESENT_TICKS(F_PRESENT)) u_panel (
        .clk(clk_pix), .tick(f_tick), .rx(P_PANEL ? panel_rx : 1'b1), .tx(panel_tx),
        .pw_en(pw_en), .pw_addr(pw_addr), .pw_data(pw_data), .pw_ack(pw_ack),
        .mb_we(wr_stb && wr_addr[7:4] == 4'h7), .mb_addr(wr_addr[3:0]), .mb_data(wr_data),
        .q_pop(rd_stb && rd_addr == 8'hA1), .q_head(pq_head), .q_data(pq_data), .present(pn_present)
    );
    ctrl_regs #(.CLK_HZ(CLK_HZ), .BAUD(115200), .NREGS(NREGS), .NSTATUS(35),
                .DEFAULTS(reg_defaults(1'b0)), .MASK(REG_MASK), .QUIET_TICKS(F_QUIET)) u_ctrl (
        .clk(clk_pix), .tick(f_tick), .rx(uart_rx), .tx(uart_tx), .regs(regs),
        .status(status_w),
        .wr_stb(wr_stb), .wr_addr(wr_addr), .wr_data(wr_data),
        .pw_en(pw_en), .pw_addr(pw_addr), .pw_data(pw_data), .pw_ack(pw_ack), .rd_stb(rd_stb), .rd_addr(rd_addr),
        .host_rx(host_rx),
        .sm_avail(sm_avail), .sm_q(sm_q), .sm_drops(sm_drops), .sm_pop(sm_pop)
    );
    // Drift: settings evolve on their own (on when R_DRIFT[0], or [6] and no host for 10 s)
    localparam integer HQW = $clog2(F_HOST + 2);
    reg  [HQW-1:0] host_quiet = {HQW{1'b1}};             // frames since the host spoke; standalone from power-up
    reg         host_absent = 1'b1;
    always @(posedge clk_pix) host_absent <= host_quiet >= F_HOST;
    // Reduced-flash mode (see feedback.v); `calm` comes from the flash governor
    reg         safe_on = 1'b0;
    wire [15:0] rg [0:NREGS-1];
    // The full-flash jumper: fitted (85 held low), the AUTOMATIC reduced-flash mode ([1]: standalone) is off and the
    // brain doesn't force it on either (it reads status 0x85 [15]); an explicit request ([0], written by a host)
    // still wins. Open, floating or unsure: reduced flash as without the jumper. Sampled once a frame, 8 frames alike to change.
    reg  [2:0]  ff_s = 3'b111;
    reg  [7:0]  ff_h = 8'hFF;
    reg         ff_fit = 1'b0;
    always @(posedge clk_pix) begin
        ff_s <= {ff_s[1:0], full_flash_n};
        if (f_tick) begin
            ff_h <= {ff_h[6:0], ff_s[2]};
            if (ff_h == 8'h00) ff_fit <= 1'b1; else if (ff_h == 8'hFF) ff_fit <= 1'b0;
        end
    end
    // The automatic mode holds until a host writes R_SAFE itself: talking alone (the brain starting up, a
    // terminal probing the serial port) does not end it
    reg         safe_wr = 1'b0;
    always @(posedge clk_pix) if (wr_stb && wr_addr == R_SAFE) safe_wr <= 1'b1;
    always @(posedge clk_pix) safe_on <= P_SAFE && (rg[R_SAFE][0] || (rg[R_SAFE][1] && (host_absent || !safe_wr) && !ff_fit));
    wire [7:0]  calm, n_risk;                              // flash governor (feedback.v)
    always @(posedge clk_pix)
        if (host_rx) host_quiet <= {HQW{1'b0}};
        else if (f_tick && host_quiet != {HQW{1'b1}}) host_quiet <= host_quiet + 1'b1;
    genvar ri;
    generate for (ri = 0; ri < NREGS; ri = ri + 1) begin : g_rg
        assign rg[ri] = regs[ri*16 +: 16];
    end endgenerate

    // ---------------- Audio (PCM1808 over I2S) ----------------
    i2s_rx u_i2s (
        .clk(clk_pix), .rst(rst), .scki(audio_sck), .bck(audio_bck), .lrck(audio_lrck), .dout(audio_dout),
        .left(au_l), .right(au_r), .valid(au_valid)
    );
    wire [15:0] tap_q; wire tap_v;                       // audio samples as made (attractor.v's portrait)
    // (in silence the brain switches the portrait off)
    reg  [15:0] pt_q = 16'd0; reg pt_v = 1'b0;
    always @(posedge clk_pix) begin
        pt_v <= tap_v;
        pt_q <= tap_q;
    end
    // the brain analyses the audio itself (firmware/bl616_brain/audio.c) from a
    // 24 kHz mono stream the control link drains ('S'); the audio status words show what the brain
    // puts in the mailbox (0x70: level, beat), so status readers and the beat LED still see them
    audio_tap u_atap (
        .clk(clk_pix), .valid(P_AUDIO ? au_valid : 1'b0), .left(au_l), .right(au_r),
        .pop(sm_pop), .q(sm_q), .avail(sm_avail), .drops(sm_drops), .tap_q(tap_q), .tap_v(tap_v));
    reg  [15:0] mb_audio = 16'd0;
    always @(posedge clk_pix) if (wr_stb && wr_addr == 8'h70) mb_audio <= wr_data;
    assign au_level = mb_audio[7:0]; assign au_beat = mb_audio[15:8];
    assign au_bass = 8'd0; assign au_mid = 8'd0; assign au_treble = 8'd0; assign au_present = mb_audio[7:0] != 8'd0;

    // ---------------- SDRAM (controller + self-test + arbiter) ----------------
    // clients: see the arbiter chain below; the memory test takes over when enabled
    wire        fb_req, fb_we, ca_req, ca_we;
    wire [20:0] fb_addr, ca_addr_sd;
    wire [31:0] fb_wdata, ca_wdata;
    wire        ca_ready, ca_rvalid, fb_ready, fb_rvalid;
    wire        arb_req, arb_we;
    wire [3:0]  arb_wm;
    wire [20:0] arb_addr;
    wire [31:0] arb_wdata;
    // R_SDRAM: [2:0] read-capture setting, [3] run the memory test, [4] sweep the capture setting, [5] auto calibration
`ifdef MEMTEST
    wire        mt_en = rg[R_SDRAM][3];
`else
    wire        mt_en = 1'b0;                  // memory test not built (build.tcl memtest)
`endif
    wire [2:0]  mt_sel;
    wire        mt_req, mt_we;
    wire [20:0] mt_addr;
    wire [31:0] mt_wdata;
    wire        sd_ready, sd_rd_valid;
    // read-capture self-calibration (sdram_cal.v): after power-up and whenever R_SDRAM is written
    // with [5] auto set; the clients wait for it. [2:0] is the manual setting (used when auto is off
    // or nothing passed).
    wire [20:0] cal_addr;
    wire [31:0] cal_wdata;
    // A re-run is invisible: it waits for a stretch with no display reads due (CAL_Y: HDMI just after the
    // frame starts in the blanking, ~92k clocks before the first line; LCD content line 581, where the content frame's
    // blanking and the panel's second blanking overlap, ~178k clocks) and the clients only stall meanwhile (no grant:
    // ~50k clocks) instead of stopping (mem_ok low would make the compositor drop its frame and the LCD go black -- a
    // visible blink). Only the power-up run holds the clients off.
    reg         sd_init_q = 1'b0, cal_bz = 1'b0, cal_done1 = 1'b0, cal_pend = 1'b0;
    wire        cal_auto = rg[R_SDRAM][5];
    reg  [2:0]  cal_wq = 3'd0;                       // (the register itself updates two clocks after wr_stb)
`ifdef LCD
    localparam [11:0] CAL_Y = 12'd581;
`elsif HD720
    localparam [11:0] CAL_Y = 12'd1103;              // (720p: content lines 1103-1124 = the second output frame's
                                                     //  blanking, ~48k clocks)
`else
    localparam [11:0] CAL_Y = V_ACTIVE + 3;
`endif
    wire        cal_start = cal_auto && !mt_en && ((sd_init && !sd_init_q) || (sd_init && cal_pend && x == 12'd0 && y == CAL_Y));
    always @(posedge clk_pix) begin
        sd_init_q <= sd_init;
        cal_wq <= {cal_wq[1:0], wr_stb && wr_addr == R_SDRAM};
        if (cal_wq[2]) cal_pend <= 1'b1;
        if (cal_start) cal_pend <= 1'b0;
        if (cal_busy) cal_bz <= 1'b1;
        if (cal_bz && !cal_busy) cal_done1 <= 1'b1;      // (the first run is over)
        if (rst || !sd_init) begin cal_bz <= 1'b0; cal_done1 <= 1'b0; cal_pend <= 1'b0; end
    end
    wire [2:0]  rd_sel_eff = (cal_auto && cal_ok) ? cal_best : rg[R_SDRAM][2:0];
`ifdef SD2X
    assign sd_ph = cal_auto ? cal_ph : 4'd0;             // (manual capture: the nominal phase)
`endif
    wire        mem_ok = sd_init && !mt_en && (cal_done1 || !cal_auto);              // clients may run (a re-run: they stall)
    wire        own = mt_en || cal_own;                                             // bus taken over (calibration:
                                                                                    //  after its drain, sdram_cal.v)
    wire        sd_hold = own || cal_busy;                                         // no grants to the clients
    wire [31:0] sd_rd_data;
    wire        fs_idle;                                 // (the 720p frame store: no burst out; calibration waits for it)
`ifdef HD720
    wire        fs_tog, fs_we, fs_urg, fs_done, fs_ring_we;   // (its commands to sdram_fs.v, its buffers' ports there)
    wire [13:0] fs_base;
    wire [2:0]  fs_buf;
    wire        fs_sm_en;
    wire [9:0]  fs_sm_addr;
    wire [31:0] fs_sm_q;
    wire [9:0]  fs_ring_addr;
`else
    assign fs_idle = 1'b1;
`endif
`ifdef SD2X
    // the controller on the SDRAM clock behind the bridge (sdram_cdc.v); the 720p build's controller takes the
    // frame store's chunks beside it (sdram_fs.v)
    wire        s_req, s_we, s_ready, s_rd_valid, s_init;
    wire [20:0] s_addr;
    wire [31:0] s_wdata, s_rd_data;
    wire [3:0]  s_wm;
    wire [2:0]  s_rd_sel;
    sdram_cdc u_sdcdc (
        .clk(clk_pix), .rst(rst), .rd_sel(mt_en ? mt_sel : cal_own ? cal_try : rd_sel_eff),
        .req(mt_en ? mt_req : cal_own ? cal_req : (arb_req && !cal_busy)), .we(mt_en ? mt_we : cal_own ? cal_we : arb_we),
        .addr(mt_en ? mt_addr : cal_own ? cal_addr : arb_addr), .wdata(mt_en ? mt_wdata : cal_own ? cal_wdata : arb_wdata), .wm(own ? 4'd0 : arb_wm),
        .ready(sd_ready), .rd_valid(sd_rd_valid), .rd_data(sd_rd_data), .init_done(sd_init),
        .clk_sd(clk_sd), .rst_sd(rst_sd), .s_req(s_req), .s_we(s_we), .s_addr(s_addr), .s_wdata(s_wdata),
        .s_wm(s_wm), .s_rd_sel(s_rd_sel), .s_ready(s_ready), .s_rd_valid(s_rd_valid), .s_rd_data(s_rd_data), .s_init_done(s_init), .idle(sd_idle));
`ifdef HD720
    sdram_fs u_sdram (
        .c_tog(fs_tog), .c_we(fs_we), .c_base(fs_base), .c_buf(fs_buf), .c_urg(fs_urg), .c_done(fs_done),
        .sm_en(fs_sm_en), .sm_addr(fs_sm_addr), .sm_q(fs_sm_q), .ring_we(fs_ring_we), .ring_addr(fs_ring_addr),
`elsif SD100
    // (99 MHz, 10.1 ns: tRP / tRCD 18 ns, tRAS 42 ns, tWR 15 ns, tRFC 66 ns, refresh every 14.1 us)
    sdram #(.T_INIT_CYCLES(30000), .CL(2), .T_RP(2), .T_RCD(2), .T_RAS(5), .T_WR(2), .T_RFC(7), .T_MRD(2), .T_REFI(1400)) u_sdram (
`else
    // (135 MHz, 7.41 ns, CL 3: tRP / tRCD 18 ns, tRAS 42 ns, tRFC 66 ns, refresh every 13.3 us)
    sdram #(.T_INIT_CYCLES(30000), .CL(3), .T_RP(3), .T_RCD(3), .T_RAS(7), .T_WR(2), .T_RFC(10), .T_MRD(2), .T_REFI(1800)) u_sdram (
`endif
        .clk(clk_sd), .clk_o(clk_sd_p), .rst(rst_sd), .rd_sel(s_rd_sel),
        .req(s_req), .we(s_we), .addr(s_addr), .wdata(s_wdata), .wm(s_wm), .ready(s_ready), .rd_valid(s_rd_valid),
        .rd_data(s_rd_data), .init_done(s_init),
`else
    assign sd_idle = 1'b1;                               // (one clock domain: reads return within ~7 clocks; the drain's 16)
    sdram u_sdram (
        .clk(clk_pix), .clk_o(clk_pix), .rst(rst), .rd_sel(mt_en ? mt_sel : cal_own ? cal_try : rd_sel_eff),
        .req(mt_en ? mt_req : cal_own ? cal_req : (arb_req && !cal_busy)), .we(mt_en ? mt_we : cal_own ? cal_we : arb_we),
        .addr(mt_en ? mt_addr : cal_own ? cal_addr : arb_addr), .wdata(mt_en ? mt_wdata : cal_own ? cal_wdata : arb_wdata), .wm(own ? 4'd0 : arb_wm),
        .ready(sd_ready), .rd_valid(sd_rd_valid), .rd_data(sd_rd_data), .init_done(sd_init),
`endif
        .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n),
        .O_sdram_ras_n(O_sdram_ras_n), .O_sdram_cas_n(O_sdram_cas_n), .O_sdram_wen_n(O_sdram_wen_n),
        .O_sdram_dqm(O_sdram_dqm), .O_sdram_addr(O_sdram_addr), .O_sdram_ba(O_sdram_ba),
        .IO_sdram_dq(IO_sdram_dq)
    );
    // SDRAM load per frame (status 0x83 [15:1] accesses / 128, 0x97 [15:9] clocks a client waited / 16384,
    // saturated): the headroom left for more clients
    reg [21:0] sd_ops_c = 22'd0, sd_wait_c = 22'd0;
    reg [14:0] sd_ops = 15'd0;
    reg [6:0]  sd_wait = 7'd0;
    always @(posedge clk_pix) begin
        if (f_tick) begin
            sd_ops <= sd_ops_c[21:7];
            sd_wait <= (sd_wait_c[21:14] > 8'd127) ? 7'd127 : sd_wait_c[20:14];
            sd_ops_c <= 22'd0; sd_wait_c <= 22'd0;
        end else if (!own && arb_req) begin
            if (sd_ready) sd_ops_c <= sd_ops_c + 1'b1;
            else          sd_wait_c <= sd_wait_c + 1'b1;
        end
    end
    // the CA first, then the compositor, then the geometry engine's picture fetch (LCD: then the stored picture
    // while no deadline is near; near one it goes first of all), then the attractor's deposits; the last port is an
    // idle spare. The fetch sits above the deposit engines: below them, a 2 x 2 fetch walking many SDRAM rows gets
    // cut (streaks); the deposit engines are paced over the frame and only draw fewer points when short
    wire        rdr_req, rdr_ready, rdr_rvalid;                    // (the engine's picture fetch; dr_ is drift's)
    wire [20:0] rdr_addr;
    wire [7:0]  rdr_miss;
    wire [3:0]  rdr_cuty;                                          // the last cut's line / 128 (status 0xA2 [7:4])
    wire [6:0]  rdr_miss7 = rdr_miss[7] ? 7'd127 : rdr_miss[6:0];   // (status 0x94 [15:9])
    wire        cf_req, cf_we, cf_ready, cf_rvalid;
    wire [20:0] cf_addr;
    wire [31:0] cf_wdata;
    wire [3:0]  cf_wm;
    wire        at_req, at_we, at_ready;
    wire [20:0] at_addr;
    wire [31:0] at_wdata;
    wire [3:0]  at_wm;
    wire        ph_req, ph_we, ph_ready, ph_rvalid;
    wire [20:0] ph_addr;
    wire [31:0] ph_wdata;
    wire [3:0]  ph_wm;
    sdram_arb u_arb (
        .clk(clk_pix), .rst(rst | own),
        .c0_wm(4'd0), .c1_wm(4'd0), .wm(cf_wm),
        .c0_req(ca_req), .c0_we(ca_we), .c0_addr(ca_addr_sd), .c0_wdata(ca_wdata),
        .c0_ready(ca_ready), .c0_rvalid(ca_rvalid),
        .c1_req(fb_req), .c1_we(fb_we), .c1_addr(fb_addr), .c1_wdata(fb_wdata),
        .c1_ready(fb_ready), .c1_rvalid(fb_rvalid),
        .req(cf_req), .we(cf_we), .addr(cf_addr), .wdata(cf_wdata),
        .ready(cf_ready), .rd_valid(cf_rvalid)
    );
    wire        a2_req, a2_we, a2_ready, a2_rvalid;
    wire [20:0] a2_addr;
    wire [31:0] a2_wdata;
    wire [3:0]  a2_wm;
`ifdef HD720
    // (720p: the fetch first. It has one line's time, the CA and the compositor four; the replay fills what they leave)
    sdram_arb u_arb2 (
        .clk(clk_pix), .rst(rst | own),
        .c0_req(rdr_req), .c0_we(1'b0), .c0_addr(rdr_addr), .c0_wdata(32'd0), .c0_wm(4'd0),
        .c0_ready(rdr_ready), .c0_rvalid(rdr_rvalid),
        .c1_req(cf_req), .c1_we(cf_we), .c1_addr(cf_addr), .c1_wdata(cf_wdata), .c1_wm(cf_wm),
        .c1_ready(cf_ready), .c1_rvalid(cf_rvalid),
        .req(a2_req), .we(a2_we), .addr(a2_addr), .wdata(a2_wdata), .wm(a2_wm),
        .ready(a2_ready), .rd_valid(a2_rvalid)
    );
`else
    sdram_arb u_arb2 (
        .clk(clk_pix), .rst(rst | own),
        .c0_req(cf_req), .c0_we(cf_we), .c0_addr(cf_addr), .c0_wdata(cf_wdata), .c0_wm(cf_wm),
        .c0_ready(cf_ready), .c0_rvalid(cf_rvalid),
        .c1_req(rdr_req), .c1_we(1'b0), .c1_addr(rdr_addr), .c1_wdata(32'd0), .c1_wm(4'd0),
        .c1_ready(rdr_ready), .c1_rvalid(rdr_rvalid),
        .req(a2_req), .we(a2_we), .addr(a2_addr), .wdata(a2_wdata), .wm(a2_wm),
        .ready(a2_ready), .rd_valid(a2_rvalid)
    );
`endif
    wire [7:0]  lo_late;                                      // (the stored picture's late counts: LCD or 720p)
`ifdef LCD
    wire        lo_req, lo_urg, lo_we, lo_ready, lo_rvalid;   // (the stored picture)
    wire        lo_hi_ready, lo_hi_rvalid;
    wire [20:0] lo_addr;
    wire [31:0] lo_wdata;
    // the stored picture while no deadline is near (lcd_out.v m_urg low): below the picture
    // fetch, above the deposit engines; near a deadline it asks first of all (u_arb5)
    wire        aL_req, aL_we, aL_ready, aL_rvalid, lo_lz_ready, lo_lz_rvalid;
    wire [20:0] aL_addr;
    wire [31:0] aL_wdata;
    wire [3:0]  aL_wm;
    sdram_arb u_arbL (
        .clk(clk_pix), .rst(rst | own),
        .c0_req(a2_req), .c0_we(a2_we), .c0_addr(a2_addr), .c0_wdata(a2_wdata), .c0_wm(a2_wm),
        .c0_ready(a2_ready), .c0_rvalid(a2_rvalid),
        .c1_req(lo_req && !lo_urg), .c1_we(lo_we), .c1_addr(lo_addr), .c1_wdata(lo_wdata), .c1_wm(4'd0),
        .c1_ready(lo_lz_ready), .c1_rvalid(lo_lz_rvalid),
        .req(aL_req), .we(aL_we), .addr(aL_addr), .wdata(aL_wdata), .wm(aL_wm),
        .ready(aL_ready), .rd_valid(aL_rvalid)
    );
`else
    wire        aL_ready, aL_rvalid;
    wire        aL_req = a2_req, aL_we = a2_we;
    wire [20:0] aL_addr = a2_addr;
    wire [31:0] aL_wdata = a2_wdata;
    wire [3:0]  aL_wm = a2_wm;
    assign a2_ready = aL_ready, a2_rvalid = aL_rvalid;
`endif
    // the attractor's deposits (write only)
    wire        a3_req, a3_we, a3_ready, a3_rvalid;
    wire [20:0] a3_addr;
    wire [31:0] a3_wdata;
    wire [3:0]  a3_wm;
    sdram_arb u_arb3 (
        .clk(clk_pix), .rst(rst | own),
        .c0_req(aL_req), .c0_we(aL_we), .c0_addr(aL_addr), .c0_wdata(aL_wdata), .c0_wm(aL_wm),
        .c0_ready(aL_ready), .c0_rvalid(aL_rvalid),
        .c1_req(at_req), .c1_we(at_we), .c1_addr(at_addr), .c1_wdata(at_wdata), .c1_wm(at_wm),
        .c1_ready(at_ready), .c1_rvalid(),
        .req(a3_req), .we(a3_we), .addr(a3_addr), .wdata(a3_wdata), .wm(a3_wm),
        .ready(a3_ready), .rd_valid(a3_rvalid)
    );
    wire        a4_req, a4_we, a4_ready, a4_rvalid;
    wire [20:0] a4_addr;
    wire [31:0] a4_wdata;
    wire [3:0]  a4_wm;
    // (lowest priority) the spare port (ph_*, tied off below)
    sdram_arb u_arb4 (
        .clk(clk_pix), .rst(rst | own),
        .c0_req(a3_req), .c0_we(a3_we), .c0_addr(a3_addr), .c0_wdata(a3_wdata), .c0_wm(a3_wm),
        .c0_ready(a3_ready), .c0_rvalid(a3_rvalid),
        .c1_req(ph_req), .c1_we(ph_we), .c1_addr(ph_addr), .c1_wdata(ph_wdata), .c1_wm(ph_wm),
        .c1_ready(ph_ready), .c1_rvalid(ph_rvalid),
        .req(a4_req), .we(a4_we), .addr(a4_addr), .wdata(a4_wdata), .wm(a4_wm),
        .ready(a4_ready), .rd_valid(a4_rvalid)
    );
`ifdef LCD
    // (first of all once a deadline is near; else u_arbL) the stored picture (lcd_out.v)
    sdram_arb u_arb5 (
        .clk(clk_pix), .rst(rst | own),
        .c0_req(lo_req && lo_urg), .c0_we(lo_we), .c0_addr(lo_addr), .c0_wdata(lo_wdata), .c0_wm(4'd0),
        .c0_ready(lo_hi_ready), .c0_rvalid(lo_hi_rvalid),
        .c1_req(a4_req), .c1_we(a4_we), .c1_addr(a4_addr), .c1_wdata(a4_wdata), .c1_wm(a4_wm),
        .c1_ready(a4_ready), .c1_rvalid(a4_rvalid),
        .req(arb_req), .we(arb_we), .addr(arb_addr), .wdata(arb_wdata), .wm(arb_wm),
        .ready(sd_ready && !sd_hold), .rd_valid(sd_rd_valid && !own)
    );
`else
    assign {arb_req, arb_we, arb_addr, arb_wdata, arb_wm} = {a4_req, a4_we, a4_addr, a4_wdata, a4_wm};
    assign a4_ready = sd_ready && !sd_hold, a4_rvalid = sd_rd_valid && !own;
`endif
`ifdef LCD
    // (lo_req is in one slot at a time: ready / returns are that slot's)
    assign lo_ready = (lo_urg ? lo_hi_ready : lo_lz_ready), lo_rvalid = lo_hi_rvalid || lo_lz_rvalid;
`endif
`ifdef SD2X
    sdram_cal #(.NPH(9), .PH0(4'd12)) u_cal (           // (the SDRAM clock's phase swept -4 .. +4 sixteenths)
`else
    sdram_cal u_cal (
`endif
        .clk(clk_pix), .rst(rst), .start(cal_start), .busy(cal_busy), .ok(cal_ok), .best(cal_best),
        .pass(cal_pass), .try_sel(cal_try), .phase(cal_ph), .wrun(cal_wrun), .wstart(cal_wst), .own(cal_own), .quiet(!(arb_req && !cal_busy) && sd_idle && fs_idle), .req(cal_req), .we(cal_we), .addr(cal_addr), .wdata(cal_wdata),
        .ready(sd_ready), .rd_valid(sd_rd_valid), .rd_data(sd_rd_data));
`ifdef MEMTEST
    sdram_test u_memtest (
        .clk(clk_pix), .rst(rst | ~sd_init), .enable(mt_en), .sweep(rg[R_SDRAM][4]),
        .fixed_sel(rg[R_SDRAM][2:0]), .rd_sel(mt_sel),
        .req(mt_req), .we(mt_we), .addr(mt_addr), .wdata(mt_wdata),
        .ready(sd_ready), .rd_valid(sd_rd_valid), .rd_data(sd_rd_data),
        .errors(mt_errors), .passes(mt_passes)
    );
`else
    assign mt_sel = 3'd0, mt_req = 1'b0, mt_we = 1'b0, mt_addr = 21'd0, mt_wdata = 32'd0;
    assign mt_errors = 128'd0, mt_passes = 16'd0;
`endif

    // Modulation + governor (updates once per frame, just after the CA's generation ends)
    wire [7:0]  m_poff, m_pstep, m_phr, m_phg, m_phb;
    wire [15:0] m_noise;
    wire [5:0]  m_thresh;
    wire [4:0]  m_states;
    wire [7:0]  m_turb, m_filt;
    wire [7:0]  m_glitch;
    wire [7:0]  m_pic, m_ogl;
    wire [7:0]  m_zoom, m_rot, m_tx, m_ty, m_cx, m_cy, fb_bright;
    wire [7:0]  fg_con_o, fg_rough_o, fg_con_c, fg_rough_c, fg_level;
    wire [6:0]  fg_struct;                             // large-scale structure: not measured (status 0x98 [15:9] reads 0)
    // modulation and the activity governor run in the brain (BL616), which writes the modulated
    // values into the base registers: pass them straight through
    assign m_poff = rg[R_POFF][7:0]; assign m_pstep = rg[R_PSTEP][7:0];
    assign m_phr = rg[R_PPH_R][7:0]; assign m_phg = rg[R_PPH_G][7:0]; assign m_phb = rg[R_PPH_B][7:0];
    assign m_noise = rg[R_NOISE]; assign m_thresh = rg[R_THRESH][5:0]; assign m_states = rg[R_STATES][4:0];
    assign m_zoom = rg[R_FB_ZOOM][7:0]; assign m_rot = rg[R_FB_ROT][7:0]; assign m_tx = rg[R_FB_TX][7:0];
    assign m_ty = rg[R_FB_TY][7:0]; assign m_cx = rg[R_FB_CX][7:0]; assign m_cy = rg[R_FB_CY][7:0];
    assign m_pic = rg[R_PIC][7:0]; assign m_ogl = rg[R_OGL][7:0]; assign m_glitch = rg[R_GLITCH][7:0];
    assign m_turb = rg[R_TURB][7:0]; assign m_filt = rg[R_TURB2][15:8];

    wire [8:0]  ca_cb_addr;      // compositor's cell address (CA row buffer and noise field)
    // Multi-scale noise field (row ring buffers, read by the CA and the compositor)
    // R_NF_CTRL: [0] reseed from field, [1] inject field states, [2] field picks neighbourhood,
    //            [3] show the field
    wire [1:0]  nf_buf_ca, nf_buf_fb;
    wire [8:0]  nf_addr_ca, nf_ready;
    wire [8:0]  nf_ca;                   // [8]: the picture is brighter than R_PICTHR there
    wire [7:0]  nf_fb;
    // The picture layer (feedback.v keeps the previous frame per 2 x 2-cell block), read by the noise
    // field. Picture -> automaton -> picture is a loop: reduced-flash mode halves its strongest
    // weights and takes it out while the flash governor is calming.
    wire [14:0] pic_addr;
    wire [7:0]  pic_q;
    reg  [7:0]  pic_w = 8'd0;
    always @(posedge clk_pix)
        pic_w <= !P_PIC ? 8'd0 : (safe_on && calm[7:6] != 2'd0) ? 8'd0 : (safe_on && m_pic > 8'd128) ? 8'd128 : m_pic;

    noise_field #(.H_ACTIVE(H_ACTIVE), .V_ACTIVE(V_ACTIVE), .CELL_LOG2(CELL_LOG2)) u_nf (
        .clk(clk_pix), .rst(rst), .x(x), .y(y), .de(de0),
        .weights({rg[R_NF_W+4][7:0], rg[R_NF_W+3][7:0], rg[R_NF_W+2][7:0], rg[R_NF_W+1][7:0], rg[R_NF_W][7:0]}),
        .drift(rg[R_NF_DRIFT][7:0]), .gradient(rg[R_NF_CTRL][7:4]),
        .w_rd(pic_w), .rd_addr(pic_addr), .rd_q(pic_q), .pic_thr(rg[R_PICTHR][7:0]), .pic_need(rg[R_RULEB][1:0] == 2'b11), .new_seed((wr_stb && wr_addr == R_RESEED)),
        .ra_buf(nf_buf_ca), .ra_addr(nf_addr_ca), .ra_q(nf_ca),
        .rb_buf(nf_buf_fb), .rb_addr(ca_cb_addr), .rb_q(nf_fb), .rows_ready(nf_ready)
    );

    // Cyclic cellular automaton (grid in SDRAM)
    wire [8:0]  ca_cb_row;
    wire [3:0]  ca_cb_state;
    wire        ca_cb_valid;
    wire [16*24-1:0] ca_palette;
    // glitch: reduced-flash mode allows only gentle address bends and slips, at a low rate
    reg  [7:0]  g_amount = 8'd0;
    reg  [3:0]  g_what = 4'd0;
    always @(posedge clk_pix) begin
`ifdef NO_MEMGLITCH
        g_amount <= 8'd0; g_what <= 4'd0;          // (variant: memory glitch left out -- synthesis prunes it)
`else
        g_amount <= (safe_on && calm[7:6] != 2'd0) ? 8'd0 : (safe_on && m_glitch > 8'd48) ? 8'd48 : m_glitch;
        g_what   <= rg[R_GLITCH][15:12] & (safe_on ? 4'b1001 : 4'b1011);   // ([2], the timing glitch: masked off, not built)
`endif
    end
    // the flash governor's calm level slows the automaton (up to 3 more frames per generation)
    reg  [8:0]  ca_div_s = 9'd0;                       // (registered: it changes at most once a frame -- timing)
    always @(posedge clk_pix) ca_div_s <= {1'b0, rg[R_DIV][7:0]} + {7'd0, calm[7:6]};
    wire [7:0]  ca_div   = ca_div_s[8] ? 8'hFF : ca_div_s[7:0];
    wire [7:0]  ca_div_pos, xf_floor;
    wire        xf_on;
    xfade u_xf (.clk(clk_pix), .en(rg[R_DIV][8]), .run(rg[R_CTRL][0]), .div(ca_div), .pos(ca_div_pos),
                .mix_floor(xf_floor), .active(xf_on));
    cyclic_ca #(.H_ACTIVE(H_ACTIVE), .V_ACTIVE(V_ACTIVE), .CELL_LOG2(CELL_LOG2)) u_ca (
        .clk(clk_pix), .rst(rst), .x(x), .y(y), .de(de0), .hs(hs0), .vs(vs0),
        .run(rg[R_CTRL][0]), .frame_div(ca_div),
        .n_states(m_states), .thresh(m_thresh), .shape(rg[R_NBHD][3:2]), .radius(rg[R_NBHD][1:0]),
        .family(rg[R_CAF][6]), .b_hi(rg[R_CAF][5:0]), .s_lo(rg[R_CAG][5:0]), .s_hi(rg[R_CAG][13:8]),
        .noise(m_noise), .reseed((wr_stb && wr_addr == R_RESEED)),
        .pal_step(m_pstep), .pal_offset(m_poff), .pal_speed(rg[R_PSPEED][7:0]),
        .pal_freq(rg[R_PFREQ][11:0]), .pal_phase({m_phb, m_phg, m_phr}),
        .nf_buf(nf_buf_ca), .nf_addr(nf_addr_ca), .nf(nf_ca),
        .fld_seed(rg[R_NF_CTRL][0]), .fld_inject(rg[R_NF_CTRL][1]), .fld_nbhd(rg[R_NF_CTRL][2]),
        .fld_gate(rg[R_NF_GATE][7:0]), .fld_tdepth(rg[R_NF_TDEPTH][7:0]),
        .ruleb(rg[R_RULEB][0]), .ruleb_pic(rg[R_RULEB][1]), .ruleb_thr(rg[R_PICTHR][7:0]), .family_b(rg[R_RULEB][2]), .thresh_b(rg[R_RULEB][8:3]),
        .b_hi_b(rg[R_RULEB][14:9]), .s_lo_b(rg[R_RULEB2][5:0]), .s_hi_b(rg[R_RULEB2][11:6]),
        .sd_ok(mem_ok), .m_req(ca_req), .m_we(ca_we), .m_addr(ca_addr_sd), .m_wdata(ca_wdata),
        .m_ready(ca_ready), .m_rvalid(ca_rvalid), .m_rdata(sd_rd_data),
        .cb_req(ca_cb_row), .cb_addr(ca_cb_addr), .cb_state(ca_cb_state), .cb_valid(ca_cb_valid),
        .palette(ca_palette),
        .activity(ca_activity), .generation(ca_gen), .div_pos(ca_div_pos), .slot_miss(ca_slot_miss)
    );

    // Compositor: CA + video feedback through the SDRAM (4 clocks latency)
    // R_FB: [0] feedback on, [3:1] blend mode, [4] sub-cell dither, [6:5] output smoothing (below)
    wire [7:0]  ca_r, ca_g, ca_b;
    wire        ca_de, ca_hs, ca_vs;
    wire [11:0] ca_x;
    // Strange attractor: points drawn as light into the feedback picture (deposits). Reduced-flash
    // mode limits its light and takes it out while the flash governor is calming.
    wire        dep_buf_sel, dep_use_fb;
    wire [8:0]  dep_row, dep_wb_done;
    reg  [7:0]  at_int = 8'd0;
    // light floor: a non-zero setting n gives 48 + n / 2, so the attractor is off or clearly there --
    // faint levels only add dust (logged pictures: contrast >= 15 in 0 % at 4..40, 25 % at 110)
    wire [7:0]  at_set = rg[R_ATTR][7:0];
    wire [7:0]  at_lit = (at_set == 8'd0) ? 8'd0 : 8'd48 + {1'b0, at_set[7:1]};
    always @(posedge clk_pix)
        at_int <= !P_ATTR ? 8'd0 : (safe_on && calm[7:6] != 2'd0) ? 8'd0 : (safe_on && at_lit > 8'd96) ? 8'd96 : at_lit;
    // (attractor motion -- a..d riding the Lorenz / LFO sources -- is the brain's: it writes the moved values)
    wire [7:0]  at_a = rg[R_ATTR_AB][7:0], at_b = rg[R_ATTR_AB][15:8], at_c = rg[R_ATTR_CD][7:0], at_d = rg[R_ATTR_CD][15:8];
    reg at_tick = 1'b0;                                 // (registered: x == 24 on line V_ACTIVE, off the timing path)
    always @(posedge clk_pix) at_tick <= (x == 12'd23 && y == V_ACTIVE);
`ifdef HD720
    wire        ab_req, ab_ready;                           // (its deposits, gathered into batches: dep_batch.v)
    wire [20:0] ab_addr;
`endif
    attractor #(.H_ACTIVE(H_ACTIVE), .V_ACTIVE(V_ACTIVE), .CELL_LOG2(CELL_LOG2)) u_attr (
        .clk(clk_pix), .rst(rst), .tick(at_tick), .intensity(at_int), .density(rg[R_ATTR][15:8]),
        .pa(at_a), .pb(at_b), .pc(at_c), .pd(at_d), .family({rg[R_ATTR_M][4], rg[R_FORM][1:0]}), .portrait(P_PORTRAIT ? rg[R_FORM][2] : 1'b0), .pfilt(rg[R_FORM][7:6]), .pauto(!rg[R_FORM][3]), .pwin(rg[R_ATTR_M][3]), .s_v(pt_v), .s_q(pt_q),
        .use_fb(dep_use_fb), .buf_sel(dep_buf_sel), .rd_row(dep_row), .wb_done(dep_wb_done),
`ifdef HD720
        .m_req(ab_req), .m_addr(ab_addr), .m_ready(ab_ready),
`else
        .m_req(at_req), .m_addr(at_addr), .m_ready(at_ready),
`endif
        .m_we(at_we), .m_wdata(at_wdata), .m_wm(at_wm),
        .points(at_points));
`ifdef HD720
    assign at_addr[20:19] = 2'd0;
    dep_batch u_batch (.clk(clk_pix), .rst(rst), .line(x == 12'd0), .i_req(ab_req), .i_addr(ab_addr[18:0]), .i_ready(ab_ready),
                       .o_req(at_req), .o_addr(at_addr[18:0]), .o_ready(at_ready));
`endif
    // The lowest-priority SDRAM port is idle (a spare client of the arbiter); status 0x9E carries the geometry
    // engine's word.
    assign ph_req = 1'b0, ph_we = 1'b0, ph_addr = 21'd0, ph_wdata = 32'd0, ph_wm = 4'd0, ph_agents = gp_stat;
    feedback #(.H_ACTIVE(H_ACTIVE), .V_ACTIVE(V_ACTIVE), .H_TOTAL(H_TOTAL), .V_TOTAL(V_TOTAL), .CELL_LOG2(CELL_LOG2)) u_fb (
        .clk(clk_pix), .rst(rst), .x(x), .y(y), .de(de0), .hs(hs0), .vs(vs0),
        .ca_addr(ca_cb_addr), .ca_state(ca_cb_state), .ca_req(ca_cb_row), .ca_valid(ca_cb_valid),
        .palette(ca_palette),
        .nf_buf(nf_buf_fb), .nf(nf_fb), .nf_ready(nf_ready),
        .fld_mdepth(rg[R_NF_MDEPTH][7:0]), .fld_ddepth(rg[R_NF_DDEPTH][7:0]), .show_field(rg[R_NF_CTRL][3] && !safe_on), .fld_src(rg[R_NF_CTRL][9:8]), .loc(rg[R_LOCAL][13:0]),
        .fb_en(rg[R_FB][0]), .mode(rg[R_FB][3:1]), .dither(rg[R_FB][4]), .mix(rg[R_FB_MIX][7:0]), .decay(rg[R_FB_DECAY][7:0]),
        .zoom(m_zoom), .rot(m_rot), .tx(m_tx), .ty(m_ty), .cxo(m_cx), .cyo(m_cy), .shift(rg[R_FB_SHIFT][7:0]),
        .dep_buf_sel(dep_buf_sel), .dep_row(dep_row), .wb_done(dep_wb_done), .dep_use_fb(dep_use_fb), .overruns(fb_overruns), .slot_miss(fb_slot_miss),
        .turb_amp(P_TURB ? m_turb : 8'd0), .turb_scale(rg[R_TURB][15:8]), .turb_speed(rg[R_TURB2][7:0]), .turb_meander(rg[R_FB_TX][15:8]), .turb_storm(rg[R_FB_TY][15:8]), .dof({rg[R_FB_CX][15:8], rg[R_FB_SHIFT][15:8]}), .m7_p(rg[R_FB_MIX][15:8]), .m7_h(rg[R_FB_DECAY][15:8]), .m7_cfg(rg[R_FB][11:8]), .dr_req(rdr_req), .dr_addr(rdr_addr), .dr_ready(rdr_ready), .dr_rvalid(rdr_rvalid), .dr_miss(rdr_miss), .dr_cuty(rdr_cuty), .gp_wr(wr_stb), .gp_wa(wr_addr), .gp_wd(wr_data), .gp_stat(gp_stat), .filt(P_FILTER ? m_filt : 8'd0), .erode(P_FILTER ? rg[R_ERODE][8] : 1'b0), .talus(rg[R_ERODE][7:0]), .safe(safe_on), .xf_floor(xf_floor), .xf_on(xf_on), .chroma(rg[R_SAFE][3:2]), .pull(rg[R_SAFE][5:4]), .truchet(P_TRU ? rg[R_TRU][12:0] : 13'd0), .calm(calm), .n_risk(n_risk),
        .g_amount(g_amount), .g_band({2'd0, rg[R_GLITCH][9:8]}), .g_what(g_what),
        .g_cxor(rg[R_GLITCH2][7:0]), .g_rxor(rg[R_GLITCH2][15:8]), .g_dxor(rg[R_GLITCH3][15:8]),
        .g_acrush(rg[R_GLITCH3][2:0]), .g_dcrush(rg[R_GLITCH3][5:3]), .g_rot(rg[R_GLITCH3][7:6]), 
        .sd_ok(mem_ok), .sd_req(fb_req), .sd_we(fb_we), .sd_addr(fb_addr), .sd_wdata(fb_wdata),
        .sd_ready(fb_ready), .sd_rd_valid(fb_rvalid), .sd_rd_data(sd_rd_data),
        .r(ca_r), .g(ca_g), .b(ca_b), .de_o(ca_de), .hs_o(ca_hs), .vs_o(ca_vs), .x_o(ca_x), .y_o(),
        .brightness(fb_bright),
        .gv_en(rg[R_FGOV][0]), .gv_rate(rg[R_FGOV][7:4]), .gv_max(rg[R_FGOV][15:8]),
        .gv_cfrac(rg[R_FGOV2][7:0]), .gv_margin(rg[R_FGOV2][15:8]),
        .contrast_o(fg_con_o), .rough_o(fg_rough_o), .contrast_c(fg_con_c), .rough_c(fg_rough_c), .struct_o(),
        .gv_level(fg_level),
        .pic_sel(rg[R_PIC_CTRL][1:0]), .pic_inv(rg[R_PIC_CTRL][2]), .pic_raddr(pic_addr), .pic_q(pic_q)
    );

    // Output smoothing between cells (display only; R_FB[6:5]: 0 off, 1 horizontal, 2 bilinear).
    // Registered outputs, so it also keeps the compositor's outputs out of the encoder's paths.
    wire [7:0]  r, g, b;
    wire        de1, hs1, vs1;
    wire [11:0] x1, y1;
    wire [7:0]  sm_r, sm_g, sm_b;
    wire        sm_de, sm_hs, sm_vs;
    wire [11:0] sm_x;
    // (the line number is not delayed with the picture: the timing generator's y, which has long stepped when a line's
    //  first pixel gets here, ~15 clocks later; oglitch.v steps y1 with x1)
    wire [11:0] sm_y = y;
    smooth #(.CELL_LOG2(CELL_LOG2)) u_smooth (
        .clk(clk_pix), .mode(P_SMOOTH ? rg[R_FB][6:5] : 2'd0),
        .r_i(ca_r), .g_i(ca_g), .b_i(ca_b), .de_i(ca_de), .hs_i(ca_hs), .vs_i(ca_vs), .x_i(ca_x), .y_i(y),
        .r(sm_r), .g(sm_g), .b(sm_b), .de_o(sm_de), .hs_o(sm_hs), .vs_o(sm_vs), .x_o(sm_x)
    );

    // Output glitch (display only): sharp bands on the finished picture. Reduced-flash mode allows
    // slips, holds and pixel blocks (no colour bends) at a low rate; the flash governor stops it.
    reg  [7:0]  og_amount = 8'd0;
    reg  [3:0]  og_what = 4'd0;
    reg         og_stop = 1'b0;
    always @(posedge clk_pix) begin
        og_amount <= !P_OGLITCH ? 8'd0 : (safe_on && m_ogl > 8'd24) ? 8'd24 : m_ogl;          // base + modulation route 15
        og_what   <= safe_on ? (rg[R_OGL][13:10] & 4'b1011) : rg[R_OGL][13:10];
        og_stop   <= safe_on && calm[7:6] != 2'd0;
    end
    wire [7:0] og_r, og_g, og_b;
`ifdef HD720
    localparam OG565 = 1;
`else
    localparam OG565 = 0;
`endif
    oglitch #(.W(H_ACTIVE), .VS_POL(SYNC_POL), .R565(OG565)) u_oglitch (
        .clk(clk_pix), .stop(og_stop), .steady(safe_on), .amount(og_amount), .band(rg[R_OGL][9:8]), .what(og_what), .trig(rg[R_OGL][15:14]),
        .crush(rg[R_OGL2][2:0]), .pix(rg[R_OGL2][5:3]), .rot(rg[R_OGL2][7:6]), .dxor(rg[R_OGL2][15:8]),
        .r_i(sm_r), .g_i(sm_g), .b_i(sm_b), .de_i(sm_de), .hs_i(sm_hs), .vs_i(sm_vs), .x_i(sm_x), .y_i(sm_y),
        .r(og_r), .g(og_g), .b(og_b), .de_o(de1), .hs_o(hs1), .vs_o(vs1), .x_o(x1), .y_o(y1)
    );
`ifdef RX_PROBE
    // BL616 bring-up probe: what arrives on the serial input after power-up, drawn as static bit
    // cells (16 px, white = 1, grey = 0) from row 480 down, left edge:
    //   x 32..159:  the first 32 bytes received (one byte per row, MSB left; dark row = not yet)
    //   x 192..447, rows 0..4 (16 bits each, MSB left): shortest pulse on the line (clocks at
    //   74.25 MHz; 645 = 115200 baud), frame of the first edge, frame of the last edge, bytes
    //   received, write commands received.
    // Known quirk: the rows can appear shifted (numbers rotated by a row, the byte grid by several); the
    // values decode correctly. Timing: this build missed 74.25 MHz on existing
    // paths (64 MHz on u_ca -> u_nf) -- fine for a bring-up check, not for normal use.
    reg [2:0]  rxp_s = 3'b111;
    reg [15:0] rxp_run = 16'd0, rxp_min = 16'hFFFF, rxp_first = 16'd0, rxp_lastf = 16'd0;
    reg [15:0] rxp_nbytes = 16'd0, rxp_nwr = 16'd0, rxp_frames = 16'd0;
    reg        rxp_seen = 1'b0;
    reg [7:0]  rxp_byte [0:31];
    reg [31:0] rxp_have = 32'd0;
    wire [7:0] rxp_d;
    wire       rxp_v;
    uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(115200)) u_rxp (.clk(clk_pix), .rx(uart_rx), .data(rxp_d), .valid(rxp_v));
    always @(posedge clk_pix) begin
        rxp_s <= {rxp_s[1:0], uart_rx};
        if (fs0 && rxp_frames != 16'hFFFF) rxp_frames <= rxp_frames + 1'b1;
        if (rxp_s[2] != rxp_s[1]) begin
            if (rxp_run >= 16'd8 && rxp_run < rxp_min) rxp_min <= rxp_run;
            rxp_run <= 16'd0;
            if (!rxp_seen) rxp_first <= rxp_frames;
            rxp_seen <= 1'b1;
            rxp_lastf <= rxp_frames;
        end else if (rxp_run != 16'hFFFF) rxp_run <= rxp_run + 1'b1;
        if (rxp_v) begin
            if (rxp_nbytes < 16'd32) begin
                rxp_byte[rxp_nbytes[4:0]] <= rxp_d;
                rxp_have[rxp_nbytes[4:0]] <= 1'b1;
            end
            if (rxp_nbytes != 16'hFFFF) rxp_nbytes <= rxp_nbytes + 1'b1;
        end
        if (wr_stb && rxp_nwr != 16'hFFFF) rxp_nwr <= rxp_nwr + 1'b1;
    end
    // drawing, from the smoothing stage's coordinates (3 clocks ahead of x1 / y1: oglitch latency)
    reg        p1_on = 1'b0, p1_grid = 1'b0, p1_edge = 1'b0;
    reg [4:0]  p1_row = 5'd0;
    reg [3:0]  p1_col = 4'd0;
    reg        p2_on = 1'b0, p2_bit = 1'b0, p2_edge = 1'b0, p2_have = 1'b0;
    reg        p3_on = 1'b0;
    reg [7:0]  p3_v = 8'd0;
    wire [11:0] py = sm_y - 12'd480;
    always @(posedge clk_pix) begin
        p1_on   <= sm_de && sm_y >= 12'd480 && sm_y < 12'd992 &&
                   ((sm_x >= 12'd32 && sm_x < 12'd160) || (sm_x >= 12'd192 && sm_x < 12'd448 && sm_y < 12'd560));
        p1_grid <= sm_x < 12'd160;
        p1_edge <= sm_x[3:0] == 4'd0 || sm_y[3:0] == 4'd0;
        p1_row  <= py[8:4];
        p1_col  <= sm_x < 12'd160 ? (sm_x - 12'd32) >> 4 : (sm_x - 12'd192) >> 4;
        // stage 2: the bit under this cell
        p2_on   <= p1_on;
        p2_edge <= p1_edge;
        if (p1_grid) begin
            p2_have <= rxp_have[p1_row];
            p2_bit  <= rxp_byte[p1_row][3'd7 - p1_col[2:0]];
        end else begin
            p2_have <= 1'b1;
            case (p1_row[2:0])
                3'd0: p2_bit <= rxp_min[4'd15 - p1_col];
                3'd1: p2_bit <= rxp_first[4'd15 - p1_col];
                3'd2: p2_bit <= rxp_lastf[4'd15 - p1_col];
                3'd3: p2_bit <= rxp_nbytes[4'd15 - p1_col];
                default: p2_bit <= rxp_nwr[4'd15 - p1_col];
            endcase
        end
        p3_on <= p2_on;
        p3_v  <= p2_edge ? 8'd0 : !p2_have ? 8'd24 : p2_bit ? 8'd255 : 8'd90;
    end
    assign r = p3_on ? p3_v : og_r;
    assign g = p3_on ? p3_v : og_g;
    assign b = p3_on ? p3_v : og_b;
`else
    // the no-brain hint (nobrain.v): no register write 20 s after configuration -> a caption until the first
    // one (on a data cable to a computer the BL616 stays a debugger; the brain's first write standalone ~12 s)
    localparam integer F_NOBRAIN = (CLK_HZ * 20 + FRAME_CLKS - 1) / FRAME_CLKS + 1;
    wire       nb_on;
    wire [7:0] nb_v;
    nobrain #(.H_ACTIVE(H_ACTIVE), .V_ACTIVE(V_ACTIVE), .GPL(CELL_LOG2 + 1), .T_FRAMES(F_NOBRAIN)) u_nobrain (
        .clk(clk_pix), .f_tick(f_tick), .wr(wr_stb), .de(sm_de), .x(sm_x), .y(sm_y), .on(nb_on), .v(nb_v)
    );
    assign r = nb_on ? nb_v : og_r;
    assign g = nb_on ? nb_v : og_g;
    assign b = nb_on ? nb_v : og_b;
`endif

    // the displayed frame's large-scale structure is not measured in this build (no room; the brain
    // does not use it): status 0x98 [15:9] reads 0.
    assign fg_struct = 7'd0;

`ifdef LCD
    // ---------------- The LCD (lcd_out.v): the line stretched to the panel's half-rate clock, each frame twice ----------------
    lcd_out #(.H_TOTAL(H_TOTAL), .V_ACTIVE(V_ACTIVE), .V_TOTAL(V_TOTAL)) u_lcd (
        .clk(clk_pix), .rst(rst), .on(!rst), .x(x1), .y(y1), .de(de1), .r(r), .g(g), .b(b),
        .mem_ok(mem_ok), .m_req(lo_req), .m_urg(lo_urg), .late(lo_late), .m_we(lo_we), .m_addr(lo_addr), .m_wdata(lo_wdata),
        .m_ready(lo_ready), .m_rvalid(lo_rvalid), .m_rdata(sd_rd_data),
        .lcd_dclk(lcd_dclk), .lcd_hs(lcd_hs), .lcd_vs(lcd_vs), .lcd_de(lcd_de),
        .lcd_r(lcd_r), .lcd_g(lcd_g), .lcd_b(lcd_b), .lcd_bl(lcd_bl)
    );
    wire hdmi_hpd = 1'b1;                              // (LED2: lit)
`else
    // ---------------- HDMI encode (TMDS video + AVI InfoFrame data island) ----------------
    wire [9:0] sym_b, sym_g, sym_r;
`ifdef HD720
    // 720p: the 1080p picture scaled to 1280 x 720 into the frame store (hd_out.v), each content frame sent twice on
    // 720p60's own timing
    wire [11:0] ox, oy;
    wire        ode, ohs, ovs;
    wire [7:0]  o_r, o_g, o_b;
    hd_out #(.H_TOTAL(H_TOTAL), .V_ACTIVE(V_ACTIVE), .V_TOTAL(V_TOTAL)) u_hd (
        .clk(clk_pix), .rst(rst), .x(x1), .y(y1), .de(de1), .r(r), .g(g), .b(b),
        .mem_ok(mem_ok), .hold(sd_hold), .idle(fs_idle), .late(lo_late),
        .c_tog(fs_tog), .c_we(fs_we), .c_base(fs_base), .c_buf(fs_buf), .c_urg(fs_urg), .c_done(fs_done),
        .clk_sd(clk_sd), .sm_en(fs_sm_en), .sm_addr(fs_sm_addr), .sm_q(fs_sm_q), .ring_we(fs_ring_we), .ring_addr(fs_ring_addr), .ring_wd(s_rd_data),
        .o_x(ox), .o_y(oy), .o_de(ode), .o_hs(ohs), .o_vs(ovs), .o_r(o_r), .o_g(o_g), .o_b(o_b)
    );
    hdmi_tx #(
        .HDMI(`HDMI_MODE), .VIC(4),
        .H_ACTIVE(1280), .H_TOTAL(1650), .V_ACTIVE(720), .V_TOTAL(750),
        .DI_LINE(720 + 5 + 5 + 2), .DI_X(1280 + 10)
    ) u_hdmi (
        .clk(clk_pix), .rst(rst), .x(ox), .y(oy), .de(ode), .hs(ohs), .vs(ovs),
        .r(o_r), .g(o_g), .b(o_b), .sym0(sym_b), .sym1(sym_g), .sym2(sym_r)
    );
`else
    hdmi_tx #(
        .HDMI(`HDMI_MODE), .VIC(VIC),
        .H_ACTIVE(H_ACTIVE), .H_TOTAL(H_TOTAL), .V_ACTIVE(V_ACTIVE), .V_TOTAL(V_TOTAL),
        .DI_LINE(V_ACTIVE + V_FP + V_SYNC + 2), .DI_X(H_ACTIVE + 10)
    ) u_hdmi (
        .clk(clk_pix), .rst(rst), .x(x1), .y(y1), .de(de1), .hs(hs1), .vs(vs1),
        .r(r), .g(g), .b(b), .sym0(sym_b), .sym1(sym_g), .sym2(sym_r)
    );
`endif

    // ---------------- Serialise + differential outputs ----------------
    wire [9:0] sym [0:3];
    assign sym[0] = sym_b;
    assign sym[1] = sym_g;
    assign sym[2] = sym_r;
    assign sym[3] = 10'b0000011111;   // TMDS clock lane: one pixel-clock period per symbol

    wire [3:0] ser;
    genvar k;
    generate
        for (k = 0; k < 4; k = k + 1) begin : g_ser
            OSER10 #(.GSREN("false"), .LSREN("true")) u_oser (
                .Q(ser[k]),
                .D0(sym[k][0]), .D1(sym[k][1]), .D2(sym[k][2]), .D3(sym[k][3]), .D4(sym[k][4]),
                .D5(sym[k][5]), .D6(sym[k][6]), .D7(sym[k][7]), .D8(sym[k][8]), .D9(sym[k][9]),
                .PCLK(clk_pix), .FCLK(clk_ser), .RESET(rst)
            );
        end
    endgenerate

    // Output standard: emulated LVDS (LVCMOS33D, ~3.3 V swing; build.tcl always defines ELVDS for HDMI), or true
    // LVDS (LVDS25, untested: no constraints file for it ships).
`ifdef ELVDS
    ELVDS_OBUF u_obuf_d0 (.I(ser[0]), .O(tmds_d_p[0]), .OB(tmds_d_n[0]));
    ELVDS_OBUF u_obuf_d1 (.I(ser[1]), .O(tmds_d_p[1]), .OB(tmds_d_n[1]));
    ELVDS_OBUF u_obuf_d2 (.I(ser[2]), .O(tmds_d_p[2]), .OB(tmds_d_n[2]));
    ELVDS_OBUF u_obuf_ck (.I(ser[3]), .O(tmds_clk_p),  .OB(tmds_clk_n));
`else
    TLVDS_OBUF u_obuf_d0 (.I(ser[0]), .O(tmds_d_p[0]), .OB(tmds_d_n[0]));
    TLVDS_OBUF u_obuf_d1 (.I(ser[1]), .O(tmds_d_p[1]), .OB(tmds_d_n[1]));
    TLVDS_OBUF u_obuf_d2 (.I(ser[2]), .O(tmds_d_p[2]), .OB(tmds_d_n[2]));
    TLVDS_OBUF u_obuf_ck (.I(ser[3]), .O(tmds_clk_p),  .OB(tmds_clk_n));
`endif

`endif

    // ---------------- Status LEDs (active low) ----------------
    // LED0: PLL locked.  LED1: heartbeat, toggles every 30 frames.
    reg [5:0] fcount = 6'd0;
    reg       beat   = 1'b0;
    always @(posedge clk_pix) begin
        if (fs0) begin
            if (fcount == 6'd29) begin fcount <= 6'd0; beat <= ~beat; end
            else fcount <= fcount + 1'b1;
        end
    end
    // LED2: HPD asserted by the sink.  LED3: UART command received (stretched).  LED4: CA running.
    // LED5: audio beat (lit while the decaying beat level is in its upper half, ~100 ms per beat).
    localparam integer RLW = $clog2(F_RXLED + 1);
    reg [RLW-1:0] rx_led = {RLW{1'b0}};                  // frames left to light (counted on fs0)
    always @(posedge clk_pix) if (wr_stb) rx_led <= F_RXLED; else if (f_tick && rx_led != 0) rx_led <= rx_led - 1'b1;
    assign amp_sd = 1'b0;
    assign sd_clk = 1'b0;
    assign led = ~{au_beat[7], rg[R_CTRL][0], rx_led != 0, hdmi_hpd, beat, pll_lock};
`ifdef FSTORE
    wire [15:0] fb_ovr_st = {lo_late, fb_overruns[7:0]};   // 0x9F: [15:12] / [11:8] LCD / 720p lines short / not stored last frame
`else
    wire [15:0] fb_ovr_st = fb_overruns;                  // 0x9F: compositor overruns since power-up
`endif
    assign status_w = {cal_wrun, cal_wst, rdr_cuty, cal_ph,                     // 0xA2: SDRAM clock phase, its window (SD2X)
                 pq_data, pq_head,                                     // 0xA1, 0xA0: external-control queue (panel.v)
                 fb_ovr_st, ph_agents, at_points, cal_ok, cal_best, mu_sections, cal_pass, n_risk, calm, mu_energy, mu_novelty, mu_lock, mu_period, fg_struct, safe_on, fb_bright, sd_wait, drift_on, fg_level, fg_rough_c, fg_con_c, fg_rough_o, fg_con_o, rdr_miss7, au_present, au_beat, au_treble, au_mid, au_bass, au_level,
                 mu_wave, mu_ramp[6:0], sd_init, mt_passes, mt_errors,   // 0x91: tempo wave / ramp for the brain
                 mod_src, ff_fit, ca_miss, fb_miss, gov_toff, gov_level,          // 0x85 [15]: the full-flash jumper fitted
                 sd_ops, ca_activity[16], ca_activity[15:0], ca_gen, 16'h4E56};
endmodule
`default_nettype wire
