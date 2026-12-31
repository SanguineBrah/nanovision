// Output-stage glitch: sharp, pixel-exact glitches on the finished picture, after the output
// smoothing and just before the HDMI encoder / LCD output (display only: the feedback memory and the automaton
// never see them). The memory glitch (feedback.v) bends the picture the feedback carries forward,
// so its bands are blended, decayed and smoothed; these are not.
//
// Rows are glitched in bands: a band starts with probability amount/256 per pixel row and lasts
// up to 7 / 31 / 127 / 255 rows (band). Each band picks a random subset of the enabled kinds
// (what; if the subset is empty, all of them) and a random horizontal offset:
//   what[0] slip    the band is shifted sideways (wrapping), read from a one-row pixel buffer
//   what[1] hold    the buffer stops being written: the band repeats the row above it (streaks)
//   what[2] colour  low bits cleared (crush), XOR on every channel (dxor), channel rotation (rot)
//   what[3] pixel   sample and hold every 2^(pix + 1) pixels (horizontal blocks)
// Trigger (trig): 0 random (above); 1 picture edges: a band starts where a row's mean brightness
// differs from the row above by more than (255 - amount) x 64 / W (r + 2g + b scale: / 30 on 1920-px
// rows, / 12.5 on the LCD's 800), so tears follow
// horizontal structure; 2 random or edges; 3 random or edges, and the slip follows the row's
// brightness instead of chance (bright rows tear further). amount 0 starts nothing.
// Budget (token bucket): one token per 8 rows, at most CAP (default 135 = 1/8 of a frame) saved up;
// each glitched row spends one, and with none left the running band ends and none starts. So on
// average at most 1/8 of the rows are glitched, in bursts of at most CAP rows. Only while
// amount >= 192 (a modulation peak: beat, novelty ...) is the budget lifted, so whole-screen
// glitching stays a rare event: covering everything for long flattens the picture much as noise
// does. (The budget is not renewed per frame: a per-frame budget puts the bands all at the bottom
// of the picture.)
// Steady (reduced-flash mode): the random band layout is kept for 16 frames (the random sequence
// restarts from the same state each frame), so bands change ~2 times a second rather than 30: a
// band re-drawn every frame over bright structure flickers, and the flash governor (which measures
// the compositor's picture) cannot see this stage. Picture-triggered bands still follow the picture.
// `stop` (the flash governor calming) ends bands and starts none.
// Latency: 3 clocks for every signal, so the syncs stay aligned with the pixels.
`default_nettype none
module oglitch #(
    parameter W = 1920,
    parameter CAP = 135,
    parameter VS_POL = 1'b1,    // vs_i's level during the pulse (it lies in the vertical blanking)
    parameter R565 = 0          // the row buffer in RGB565 (below)
) (
    input  wire        clk,
    input  wire        stop,
    input  wire        steady,
    input  wire [7:0]  amount,
    input  wire [1:0]  band,
    input  wire [3:0]  what,
    input  wire [1:0]  trig,
    input  wire [2:0]  crush,
    input  wire [2:0]  pix,
    input  wire [1:0]  rot,
    input  wire [7:0]  dxor,
    input  wire [7:0]  r_i, g_i, b_i,
    input  wire        de_i, hs_i, vs_i,
    input  wire [11:0] x_i,
    input  wire [11:0] y_i,     // may step early, within the blanking before x_i's line: y_o steps with x_o
    output reg  [7:0]  r = 8'd0, g = 8'd0, b = 8'd0,
    output reg         de_o = 1'b0, hs_o = 1'b0, vs_o = 1'b0,
    output reg  [11:0] x_o = 12'd0, y_o = 12'd0
);
    // ------------------------------------------------------------------ bands (per row)
    reg [31:0] rng = 32'h17F9_FF83;
    reg [31:0] seed = 32'h6A09_E667;
    reg [3:0]  fcnt = 4'd0;
    wire       fstart_r;                                        // (frame start, below)
    always @(posedge clk) begin
        if (fstart_r && steady) rng <= (fcnt != 4'd0) ? seed : rng;   // replay (or start) this layout
        else rng <= rng ^ (rng << 13) ^ (rng >> 17) ^ (rng << 5);
        if (fstart_r) begin
            fcnt <= fcnt + 1'b1;
            if (!steady || fcnt == 4'd0) seed <= rng;           // a new layout from here
        end
    end

    reg        act = 1'b0;
    reg [7:0]  left = 8'd0;
    reg [3:0]  ops = 4'd0;
    reg [10:0] slip = 11'd0;
    reg        de_d = 1'b0;
    // (registered every clock, so starting a band only copies them)
    reg [10:0] slip_c = 11'd0;
    reg [3:0]  ops_c = 4'd0;
    reg [7:0]  len_c = 8'd0;
    reg        start_c = 1'b0;
    reg [20:0] lacc = 21'd0, lprev = 21'd0;      // (row brightness, below; lprev holds the last row's sum)
    // the slip's offset: random, or (trig 3) the last row's brightness (lprev, below; settled a clock before the decision)
    wire [10:0] rs = (trig == 2'd3) ? lprev[18:8] : rng[26:16];
    // mod W, W's trailing zero bits passing through (1920 = 15 x 128, 800 = 25 x 32; every W used is a multiple of 32)
    // (offsets are 11 bits, up to 2047: below 2W (HDMI) one W off; the LCD's 800 needs up to two -- with one, a
    //  fifth of its slip bands would read cells 800 .. 1246 of the row buffer, never written: black runs)
    localparam LZ = (W % 128 == 0) ? 7 : 5;
    localparam [12-LZ:0] WH = W >> LZ, WH2 = 2 * WH;
    wire [11-LZ:0] rsh = {1'b0, rs[10:LZ]};
    wire [11-LZ:0] rsm = (rsh >= WH2) ? rsh - WH2 : (rsh >= WH) ? rsh - WH : rsh;
    always @(posedge clk) begin
        slip_c  <= {rsm[10-LZ:0], rs[LZ-1:0]};
        ops_c   <= ((what & rng[3:0]) != 4'd0) ? (what & rng[3:0]) : what;
        len_c   <= rng[15:8] & ((band == 2'd0) ? 8'd7 : (band == 2'd1) ? 8'd31 : (band == 2'd2) ? 8'd127 : 8'd255);
        start_c <= {rng[29:20]} < {amount, 2'b00};
    end
    // row brightness: sum of r + 2g + b over the row; at the row's end, the change from the previous row's sum,
    // |sum - previous| >> 8 (W / 256 x the change of the row's mean, r + 2g + b scale: ~7.5 x at 1920 px), decided 3
    // clocks later. (Row means change little from row to row: at >> 11 the picture trigger would hardly ever fire.)
    reg [21:0] ldif = 22'd0;                     // the change, signed
    // |ldif| >> 8 = e_m + e_c (a negative one: its bits inverted, + 1 if its low byte is 0), e_o: 64 or more
    reg [5:0]  e_m = 6'd0;
    reg        e_c = 1'b0, e_o = 1'b0;
    wire [12:0] ldif_h = ldif[20:8] ^ {13{ldif[21]}};
    always @(posedge clk) begin
        e_m <= ldif_h[5:0]; e_o <= |ldif_h[12:6];
        e_c <= ldif[21] && ldif[7:0] == 8'd0;
    end
    reg [2:0]  dph = 3'd0;                                      // decision pipeline after a row
    reg        first = 1'b1;                                    // first row of the frame: no row above
    reg [7:0]  tok = CAP;                                       // budget tokens
    reg [2:0]  rows8 = 3'd0;
    // frame start: the first active pixel after a vertical sync
    reg         vb = 1'b0;                                      // (vs seen, no picture since)
    always @(posedge clk) vb <= !de_i && (vb || vs_i == VS_POL);
    wire        fstart = de_i && vb;
    assign      fstart_r = fstart;
    wire [8:0]  tok_n = {1'b0, tok} + ((rows8 == 3'd7 && tok != CAP) ? 9'd1 : 9'd0) - {8'd0, act};
    wire        spent = amount[7:6] != 2'b11 && (tok_n[8] || tok_n == 9'd0);
    wire [9:0] lum = {2'd0, r_i} + {1'b0, g_i, 1'b0} + {2'd0, b_i};
    // |change| >> 8 > (255 - amount) / 4, as a carry: >= 64 - amount / 4
    wire [6:0]  e_s = {1'b0, e_m} + {1'b0, amount[7:2]} + {6'd0, e_c};
    wire        start_e = e_o || e_s[6];
    wire        start   = (amount != 8'd0) && what != 4'd0 &&
                          ((trig == 2'd0) ? start_c : (trig == 2'd1) ? start_e : (start_c || start_e));
    always @(posedge clk) begin
        de_d <= de_i;
        dph  <= {dph[1:0], de_d && !de_i};
        if (de_i) lacc <= lacc + {11'd0, lum};
        if (de_d && !de_i) begin
            ldif <= {1'b0, lacc} - {1'b0, lprev}; lprev <= lacc; lacc <= 21'd0;
        end
        // frame start: bands end with the frame (the budget carries on)
        if (stop || fstart) begin
            act <= 1'b0; left <= 8'd0;
            if (fstart) first <= 1'b1;
        end else if (dph[2]) begin                              // a row ended: plan the next
            first <= 1'b0;
            rows8 <= rows8 + 1'b1;
            tok   <= tok_n[8] ? 8'd0 : tok_n[7:0];
            if (spent) act <= 1'b0;                             // budget spent: no band now
            else if (act && left != 8'd0) left <= left - 1'b1;
            else if (start && !(first && trig != 2'd0)) begin
                act <= 1'b1; left <= len_c; ops <= ops_c; slip <= slip_c;
            end else act <= 1'b0;
        end
    end

    // ------------------------------------------------------------------ stage 0: row buffer
    // the row kept as 24 bits a pixel, or (R565: the 720p build, whose picture is scaled to 2/3 and stored in RGB565
    // anyway -- hd_out.v) as RGB565 pixel pairs' means: two block RAMs fewer
    // (W <= 1024, the LCD: 1024 deep, one block RAM fewer)
    localparam LBW = R565 ? 16 : 24;
    localparam LBD = (R565 || W <= 1024) ? 1024 : 2048;
    reg [LBW-1:0] lb [0:LBD-1];
    reg [LBW-1:0] lq = {LBW{1'b0}};
    wire [23:0] q;
    wire [LBW-1:0] lw;
    wire          lwe;
    wire [10:0]   lwa;
    reg  [23:0]   pp = 24'd0;                               // (R565: the pair's first pixel)
    wire [8:0]    sr = pp[23:16] + r_i, sg = pp[15:8] + g_i, sb = pp[7:0] + b_i;
    always @(posedge clk) pp <= {r_i, g_i, b_i};
    generate if (R565) begin : g565
        assign q   = {lq[15:11], lq[15:13], lq[10:5], lq[10:9], lq[4:0], lq[4:2]};
        assign lw  = {sr[8:4], sg[8:3], sb[8:4]};
        assign lwe = x_i[0];
        assign lwa = {1'b0, x_i[10:1]};
    end else begin : g888
        assign q   = lq;
        assign lw  = {r_i, g_i, b_i};
        assign lwe = 1'b1;
        assign lwa = (W <= 1024) ? {1'b0, x_i[9:0]} : x_i[10:0];
    end endgenerate
    wire [11:0] ra0 = {1'b0, x_i[10:0]} + {1'b0, slip};
    wire [11-LZ:0] rah = (ra0[11:LZ] >= WH) ? ra0[11:LZ] - WH : ra0[11:LZ];   // (mod W, as above)
    wire [10:0] ra  = {rah[10-LZ:0], ra0[LZ-1:0]};
    wire        act_e = act && !fstart;                     // (a band never reaches into a new frame)
    wire        hold = act_e && ops[1];
    wire [10:0] rda = (act_e && ops[0]) ? ra : x_i[10:0];
    always @(posedge clk) begin
        if (de_i && !hold && lwe) lb[lwa] <= lw;
        lq <= lb[R565 ? {1'b0, rda[10:1]} : (W <= 1024) ? {1'b0, rda[9:0]} : rda];
    end

    // ------------------------------------------------------------------ stage 1
    reg [23:0] p1 = 24'd0;
    reg        de1 = 1'b0, hs1 = 1'b0, vs1 = 1'b0;
    reg [11:0] x1 = 12'd0;
    reg        use_q = 1'b0, pixel1 = 1'b0, colour1 = 1'b0;
    always @(posedge clk) begin
        p1 <= {r_i, g_i, b_i};
        de1 <= de_i; hs1 <= hs_i; vs1 <= vs_i; x1 <= x_i;
        use_q   <= act_e && (ops[0] || ops[1]);
        pixel1  <= act_e && ops[3];
        colour1 <= act_e && ops[2];
    end

    // ------------------------------------------------------------------ stage 2: blocks
    wire [23:0] s1 = use_q ? q : p1;
    // (block size by the screen: the LCD's 800 px one step smaller, so the largest is 128 px -- 16 % of the width,
    //  near HDMI's 256 of 1920; unscaled, blocks would be a third of the screen wide)
    localparam integer PIXDN = (W < 1280) ? 1 : 0;
    wire [2:0]  pix_e = (pix > PIXDN) ? pix - PIXDN : 3'd0;
    wire [10:0] pmask = (11'd2 << pix_e) - 11'd1;
    reg  [23:0] held = 24'd0;                   // (p2 is held: no separate register)
    wire [23:0] p2 = held;
    reg         de2 = 1'b0, hs2 = 1'b0, vs2 = 1'b0, colour2 = 1'b0;
    reg  [11:0] x2 = 12'd0;
    wire        take = !pixel1 || (x1[10:0] & pmask) == 11'd0;
    always @(posedge clk) begin
        if (take) held <= s1;
        de2 <= de1; hs2 <= hs1; vs2 <= vs1; x2 <= x1; colour2 <= colour1;
    end

    // ------------------------------------------------------------------ stage 3: colour
    wire [7:0] cm = ~((8'd1 << crush) - 8'd1);
    // the channels rotated, then crushed and XORed (rows without colour: no rotation, all bits kept, XOR 0)
    wire [1:0] rt = colour2 ? rot : 2'd0;
    wire [7:0] km = colour2 ? cm : 8'hFF, kx = colour2 ? dxor : 8'd0;
    wire [7:0] sr3 = (rt == 2'd0) ? p2[23:16] : (rt == 2'd1) ? p2[15:8] : p2[7:0];
    wire [7:0] sg3 = (rt == 2'd1) ? p2[7:0] : (rt == 2'd2) ? p2[23:16] : p2[15:8];
    wire [7:0] sb3 = (rt == 2'd0) ? p2[7:0] : (rt == 2'd2) ? p2[15:8] : p2[23:16];
    always @(posedge clk) begin
        de_o <= de2; hs_o <= hs2; vs_o <= vs2; x_o <= x2; if (x2 == 12'd0) y_o <= y_i;
        r <= (sr3 & km) ^ kx; g <= (sg3 & km) ^ kx; b <= (sb3 & km) ^ kx;
    end
endmodule
`default_nettype wire
