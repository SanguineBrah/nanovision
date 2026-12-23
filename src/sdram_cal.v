// SDRAM read-capture self-calibration, run after power-up (and on request) before any client
// starts: 256 pseudo-random words are written to a scratch area at the top of memory, then read
// back with each of the 8 capture settings (sdram.v rd_sel). A setting passes when every word
// matches. Ordered by when they actually sample the bus (IDDR: rising edge r = latency - 1, falling
// f = latency - 0.5 clocks: r2 f2 r3 f3 r4 f4 r5 f5 = settings 4 0 5 1 6 2 7 3), the middle of the
// longest passing run is chosen. Writes and reads both have to work, so a flaky write path fails too.
//
// Phase sweep (NPH > 1: the sd2x build's own SDRAM clock): the SDRAM's clock pin comes from a PLL output whose
// phase moves in 1/16 periods (0.63 ns at 99 MHz; top.v PSDA). Half-clock capture steps alone are too coarse for
// CL 2's ~5 ns read window: boards differ (some pass two settings, some none). Each of NPH phases around the nominal one
// (PH0 = -4 .. +4 sixteenths: commands are still sampled safely there) runs the whole test (writes, then the 8
// settings); for each setting the longest run of passing phases is found as the sweep goes (a run counter per
// setting: no per-phase table), and the setting with the longest run wins, at its middle phase. Each board so finds
// its own window, with margin on both sides. The test then runs once more at the chosen phase: `pass` shows that
// result, and `ok` needs the chosen setting to pass it.
// A re-run first drains the bus: `busy` stops the clients at once, but the bus (`own`, and with it the capture setting)
// is taken only once `quiet` (no request pending, every read returned) has held for 16 clocks -- switching the capture
// latency under reads in flight can deliver one of them twice, drive the crossing's credit count (sdram_cdc.v) below
// zero and hang the bus (a power-up run has nothing in flight). After ~1 ms it goes ahead.
// The phase only ever moves one sixteenth at a time, each step followed by a settling pause: jumping it 4..6 steps at
// once (back to the first phase at a re-run) can hang the bus.
`default_nettype none
module sdram_cal #(
    parameter [20:0] BASE = 21'h1FFF00,         // scratch: the last 256 words (unused by anything)
    parameter integer NPH = 1,                   // phases swept (1: none, the SDRAM clock is not adjustable)
    parameter [3:0]  PH0 = 4'd12                 // the first phase (-4 sixteenths)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,                    // pulse
    output reg         busy = 1'b0,
    output reg         own = 1'b0,               // the bus is the calibration's (after the drain; until the end)
    input  wire        quiet,                    // no client request pending, no read in flight
    output reg         ok = 1'b0,                // a passing setting was found
    output reg  [2:0]  best = 3'd5,
    output reg  [7:0]  pass = 8'd0,              // per setting
    output reg  [2:0]  try_sel = 3'd0,           // capture setting while busy
    output reg  [3:0]  phase = 4'd0,             // SDRAM clock phase: the one being tried while busy, then the chosen one
    output reg  [3:0]  wrun = 4'd0,              // the chosen setting's run of passing phases: length
    output reg  [3:0]  wstart = 4'd0,            //  and first (0 = PH0) (status)
    // to the controller (while busy)
    output reg         req = 1'b0,
    output reg         we = 1'b0,
    output wire [20:0] addr,                     // (BASE's low byte 0: the word's index is the issue count)
    output wire [31:0] wdata,
    input  wire        ready,
    input  wire        rd_valid,
    input  wire [31:0] rd_data
);
    localparam C_IDLE = 4'd0, C_WRITE = 4'd1, C_SET = 4'd2, C_READ = 4'd3, C_PICK = 4'd4, C_PICK2 = 4'd5,
               C_PH = 4'd6, C_DRAIN = 4'd8;
    reg [3:0]  cs = C_IDLE;
    reg [8:0]  n_iss, n_ret;
    reg [31:0] gen;                              // pattern generator: the write side, then the check side
    reg        err;
    reg [16:0] tmr = 17'd0;                      // the drain's time-out, the phase steps' pause, the settings' settle
    assign addr = {BASE[20:8], n_iss[7:0]};
    assign wdata = gen;
    function [31:0] lfsr; input [31:0] v; lfsr = {v[30:0], v[31] ^ v[21] ^ v[1] ^ v[0]}; endfunction
    // time order of the settings and the longest passing run
    function [2:0] ord; input [2:0] k;
        case (k) 0: ord = 3'd4; 1: ord = 3'd0; 2: ord = 3'd5; 3: ord = 3'd1;
                 4: ord = 3'd6; 5: ord = 3'd2; 6: ord = 3'd7; default: ord = 3'd3; endcase
    endfunction
    reg [3:0]  k, run, brun = 4'd0, bstart, rstart;
    // phase sweep
    reg [3:0]  prun [0:7];                       // per setting: its current run of passing phases
    reg [3:0]  pst  [0:7];                       //  and where it started
    reg [3:0]  pi = 4'd0;                        // phase index being tested (0 = PH0)
    reg [2:0]  bk = 3'd0;                        // the longest run's setting
    reg        vfy = 1'b0;                       // the final test at the chosen phase
    wire [3:0] cr = prun[try_sel];
    // a setting's result (C_READ, n_ret = 256) extends its run; the longest so far, with this result counted
    wire       bup = (NPH > 1) && !vfy && !err && (cr + 1'b1 > brun);
    wire [3:0] brun_n = bup ? cr + 1'b1 : brun;
    wire [3:0] bst_n  = !bup ? bstart : (cr == 4'd0) ? pi : pst[try_sel];
    wire [2:0] bk_n   = bup ? try_sel : bk;
    reg [4:0]  qcnt = 5'd0;                      // drain: clocks quiet in a row
    reg [3:0]  ptgt = 4'd0;                      // where the phase is walking to
    wire [3:0] pu = phase ^ 4'd8, tu = ptgt ^ 4'd8;   // (offset binary: -8 .. 7 as 0 .. 15, for the direction)
    integer    j;

    always @(posedge clk) begin
        case (cs)
        C_IDLE: if (start) begin
            busy <= 1'b1; pi <= 4'd0; qcnt <= 5'd0; tmr <= 17'd0; cs <= C_DRAIN;
        end
        C_DRAIN: begin                           // wait for the bus to empty, then take it
            qcnt <= quiet ? qcnt + 1'b1 : 5'd0; tmr <= tmr + 1'b1;
            if (qcnt[4] || tmr[16]) begin
            own <= 1'b1;
            if (NPH > 1) begin
                ptgt <= PH0; vfy <= 1'b0; brun <= 4'd0; tmr <= 17'd0; cs <= C_PH;
                for (j = 0; j < 8; j = j + 1) prun[j] <= 4'd0;
            end
            else begin
                n_iss <= 9'd0; gen <= 32'h1234_5678; req <= 1'b1; we <= 1'b1; cs <= C_WRITE;
            end
            end
        end
        C_PH: begin                              // walk the clock phase to ptgt (a step, then a pause, ...); then
            tmr <= {7'd0, tmr[9:0] + 1'b1};      // write the pattern
            if (&tmr[9:0]) begin
                if (phase != ptgt) phase <= (tu > pu) ? phase + 1'b1 : phase - 1'b1;   // (tmr wraps to 0: a pause)
                else begin n_iss <= 9'd0; gen <= 32'h1234_5678; req <= 1'b1; we <= 1'b1; cs <= C_WRITE; end
            end
        end
        C_WRITE: if (ready) begin                // one word accepted per ready
            n_iss <= n_iss + 1'b1;
            gen <= lfsr(gen);
            if (n_iss == 9'd255) begin req <= 1'b0; we <= 1'b0; try_sel <= 3'd0; tmr <= 17'd0; cs <= C_SET; end
        end
        C_SET: begin                             // let the capture setting and the bus settle
            tmr <= {12'd0, tmr[4:0] + 1'b1};
            if (&tmr[4:0]) begin
                n_iss <= 9'd0; n_ret <= 9'd0; err <= 1'b0; gen <= 32'h1234_5678;
                req <= 1'b1; we <= 1'b0;
                cs <= C_READ;
            end
        end
        C_READ: begin
            if (req && ready) begin
                n_iss <= n_iss + 1'b1;
                if (n_iss == 9'd255) req <= 1'b0;
            end
            if (rd_valid) begin
                n_ret <= n_ret + 1'b1;
                if (rd_data != gen) err <= 1'b1;
                gen <= lfsr(gen);
            end
            if (n_ret == 9'd256) begin
                pass[try_sel] <= !err;
                tmr <= 17'd0;
                if (NPH > 1 && !vfy) begin       // this setting's run of passing phases
                    prun[try_sel] <= err ? 4'd0 : cr + 1'b1;
                    if (!err && cr == 4'd0) pst[try_sel] <= pi;
                    brun <= brun_n; bstart <= bst_n; bk <= bk_n;
                end
                if (try_sel == 3'd7) begin
                    k <= 4'd0; run <= 4'd0;
                    if (NPH == 1) begin brun <= 4'd0; cs <= C_PICK; end
                    else if (vfy) begin          // done: the chosen setting must pass at the chosen phase
                        ok <= (brun != 4'd0) && ((best == 3'd7) ? !err : pass[best]);
                        busy <= 1'b0; own <= 1'b0; cs <= C_IDLE;
                    end else if (pi == NPH - 1) begin   // the sweep is done: walk to the longest run's middle, test there
                        best <= bk_n; wrun <= brun_n; wstart <= bst_n; vfy <= 1'b1;
                        ptgt <= (brun_n != 4'd0) ? PH0 + bst_n + ((brun_n - 1'b1) >> 1) : 4'd0;   // (none: nominal)
                        cs <= C_PH;
                    end else begin pi <= pi + 1'b1; ptgt <= ptgt + 1'b1; cs <= C_PH; end
                end else begin try_sel <= try_sel + 1'b1; cs <= C_SET; end
            end
        end
        C_PICK: if (NPH == 1) begin              // longest run of passes in time order (no sweep only: pruned otherwise)
            if (k == 4'd8) cs <= C_PICK2;
            else begin
                if (pass[ord(k[2:0])]) begin
                    if (run == 4'd0) rstart <= k;
                    if (run + 1'b1 > brun) begin brun <= run + 1'b1; bstart <= (run == 4'd0) ? k : rstart; end
                    run <= run + 1'b1;
                end else run <= 4'd0;
                k <= k + 1'b1;
            end
        end
        default: if (NPH == 1) begin             // C_PICK2
            ok <= (brun != 4'd0);
            if (brun != 4'd0) best <= ord(bstart[2:0] + brun[3:1]);       // middle (upper middle if even)
            busy <= 1'b0; own <= 1'b0; cs <= C_IDLE;
        end
        endcase
        if (rst) begin cs <= C_IDLE; busy <= 1'b0; own <= 1'b0; req <= 1'b0; end
    end
endmodule
`default_nettype wire
