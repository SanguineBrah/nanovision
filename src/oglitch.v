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
    parameter GAP = 4096        // clocks without de that mean vertical blanking (> a line's blanking)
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
    input  wire [11:0] x_i, y_i,
    output reg  [7:0]  r = 8'd0, g = 8'd0, b = 8'd0,
    output reg         de_o = 1'b0, hs_o = 1'b0, vs_o = 1'b0,
    output reg  [11:0] x_o = 12'd0, y_o = 12'd0
);
    // ------------------------------------------------------------------ bands (per row)
    reg [31:0] rng = 32'h6A09_E667;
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
    wire [10:0] rs = {rng[26:16]};
    // (offsets are 11 bits, up to 2047: below 2W (HDMI) one W off; the LCD's 800 needs up to two -- with one, a
    //  fifth of its slip bands would read cells 800 .. 1246 of the row buffer, never written: black runs)
    localparam [11:0] W2 = 2 * W;
    always @(posedge clk) begin
        slip_c  <= ({1'b0, rs} >= W2) ? rs - W2[10:0] : (rs >= W) ? rs - W : rs;
        ops_c   <= ((what & rng[3:0]) != 4'd0) ? (what & rng[3:0]) : what;
        len_c   <= rng[15:8] & ((band == 2'd0) ? 8'd7 : (band == 2'd1) ? 8'd31 : (band == 2'd2) ? 8'd127 : 8'd255);
        start_c <= {rng[29:20]} < {amount, 2'b00};
    end
    // row brightness: sum of r + 2g + b over the row; at the row's end, |sum - previous row's sum|
    // >> 8 (W / 256 x the change of the row's mean, r + 2g + b scale: ~7.5 x at 1920 px), decided 3 clocks
    // later. (Row means change little from row to row: at >> 11 the picture trigger would hardly ever fire.)
    reg [20:0] lacc = 21'd0, lprev = 21'd0;      // (lprev holds the last row's sum)
    // |lacc - lprev|: lacc < lprev is the sign of lacc - lprev, formed anyway (no comparator; the two
    // subtractions stay in parallel, so the path is no longer)
    wire [21:0] ld_d = {1'b0, lacc} - {1'b0, lprev};
    wire [20:0] ld_e = lprev - lacc;
    wire [20:0] ld_a = ld_d[21] ? ld_e : ld_d[20:0];
`ifdef OG_NO_LDIF
    wire [20:0] ldif_c = ld_a;                                          // (variant OG_NO_LDIF: no ldif register)
`else
    reg [20:0] ldif = 21'd0;
`endif
    reg [7:0]  edge8 = 8'd0;
    reg [2:0]  dph = 3'd0;                                      // decision pipeline after a row
    reg        first = 1'b1;                                    // first row of the frame: no row above
    reg [7:0]  tok = CAP;                                       // budget tokens
    reg [2:0]  rows8 = 3'd0;
    // frame start: the first active row after vertical blanking, found from de alone (a gap without
    // de longer than any line's blanking): no assumption about where vs or y sit relative to the
    // picture rows (they only matter in blanking for HDMI).
    reg [12:0] gap = 13'd0;
    always @(posedge clk) gap <= de_i ? 13'd0 : (gap == 13'h1FFF) ? gap : gap + 1'b1;
    wire        fstart = de_i && !de_d && gap >= GAP;
    assign      fstart_r = fstart;
    wire [8:0]  tok_n = {1'b0, tok} + ((rows8 == 3'd7 && tok != CAP) ? 9'd1 : 9'd0) - {8'd0, act};
    wire        spent = amount[7:6] != 2'b11 && (tok_n[8] || tok_n == 9'd0);
    wire [9:0] lum = {2'd0, r_i} + {1'b0, g_i, 1'b0} + {2'd0, b_i};
    wire [10:0] cslip0 = lprev[18:8];
    wire [10:0] cslip  = ({1'b0, cslip0} >= W2) ? cslip0 - W2[10:0] : (cslip0 >= W) ? cslip0 - W : cslip0;
    wire        start_e = edge8 > ((8'd255 - amount) >> 2);
    wire        start   = (amount != 8'd0) && what != 4'd0 &&
                          ((trig == 2'd0) ? start_c : (trig == 2'd1) ? start_e : (start_c || start_e));
    always @(posedge clk) begin
        de_d <= de_i;
        dph  <= {dph[1:0], de_d && !de_i};
        if (de_i) lacc <= lacc + {11'd0, lum};
`ifdef OG_NO_LDIF
        // (edge8 straight from the difference, one clock after the row's end; no ldif)
        if (de_d && !de_i) begin
            edge8 <= (ldif_c[20:8] > 13'd255) ? 8'd255 : ldif_c[15:8]; lprev <= lacc; lacc <= 21'd0;
        end
`else
        if (de_d && !de_i) begin
            ldif <= ld_a; lprev <= lacc; lacc <= 21'd0;
        end
        if (dph[1]) edge8 <= (ldif[20:8] > 13'd255) ? 8'd255 : ldif[15:8];
`endif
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
                act <= 1'b1; left <= len_c; ops <= ops_c; slip <= (trig == 2'd3) ? cslip : slip_c;
            end else act <= 1'b0;
        end
    end

    // ------------------------------------------------------------------ stage 0: row buffer
    reg [23:0] lb [0:2047];
    reg [23:0] q = 24'd0;
    wire [11:0] ra0 = {1'b0, x_i[10:0]} + {1'b0, slip};
    wire [10:0] ra  = (ra0 >= W) ? ra0 - W : ra0[10:0];
    wire        act_e = act && !fstart;                     // (a band never reaches into a new frame)
    wire        hold = act_e && ops[1];
    always @(posedge clk) begin
        if (de_i && !hold) lb[x_i[10:0]] <= {r_i, g_i, b_i};
        q <= lb[(act_e && ops[0]) ? ra : x_i[10:0]];
    end

    // ------------------------------------------------------------------ stage 1
    reg [23:0] p1 = 24'd0;
    reg        de1 = 1'b0, hs1 = 1'b0, vs1 = 1'b0;
    reg [11:0] x1 = 12'd0, y1 = 12'd0;
    reg        use_q = 1'b0, pixel1 = 1'b0, colour1 = 1'b0;
    always @(posedge clk) begin
        p1 <= {r_i, g_i, b_i};
        de1 <= de_i; hs1 <= hs_i; vs1 <= vs_i; x1 <= x_i; y1 <= y_i;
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
    reg  [11:0] x2 = 12'd0, y2 = 12'd0;
    wire        take = !pixel1 || (x1[10:0] & pmask) == 11'd0;
    always @(posedge clk) begin
        if (take) held <= s1;
        de2 <= de1; hs2 <= hs1; vs2 <= vs1; x2 <= x1; y2 <= y1; colour2 <= colour1;
    end

    // ------------------------------------------------------------------ stage 3: colour
    wire [7:0] cm = ~((8'd1 << crush) - 8'd1);
    wire [7:0] cr = (p2[23:16] & cm) ^ dxor;
    wire [7:0] cg = (p2[15:8]  & cm) ^ dxor;
    wire [7:0] cb = (p2[7:0]   & cm) ^ dxor;
    always @(posedge clk) begin
        de_o <= de2; hs_o <= hs2; vs_o <= vs2; x_o <= x2; y_o <= y2;
        if (!colour2) begin
            r <= p2[23:16]; g <= p2[15:8]; b <= p2[7:0];
        end else case (rot)
            2'd0: begin r <= cr; g <= cg; b <= cb; end
            2'd1: begin r <= cg; g <= cb; b <= cr; end
            2'd2: begin r <= cb; g <= cr; b <= cg; end
            default: begin r <= cb; g <= cg; b <= cr; end
        endcase
    end
endmodule
`default_nettype wire
