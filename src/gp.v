// Geometry processor (wiki: Geometry-Engine; tools/gp_asm.py is its assembler and instruction-accurate
// model, sim/tb_gp.v compares the two). A small sequential processor: it sleeps until an event (FRAME, ROW,
// LINE), runs that event's program to END, and sleeps again. The brain loads its program, table, parameters
// and entry addresses through a write port at any time (stop it first: run = 0).
//
// Three clocks an instruction in sequence (decode + operands, the ALU's parts, execute -- decode prefetches pc + 1);
// a taken branch, JMP, CALL or RET takes four (a fetch of its own), TBL five. Results reach the next decode by a
// bypass. SHL / SHR / SAR are one-clock barrel shifts; MUL and DIV run a bit a clock: no wide multipliers. No signed
// arithmetic (Gowin synthesis and simulation can disagree on it): two's complement by hand.
module gp (
    input  wire        clk,
    input  wire        rst,
    // events (pulses)
    input  wire        ev_frame, ev_row, ev_line,
    // inputs (IN 0 .. 11; geng.v ties 4..7 -- beat phase, beat, level, bars -- to 0)
    input  wire [11:0] in_y,
    input  wire [11:0] in_ry,        // IN Y in a ROW event (geng: 2 x 2 cells in line mode, the row's first line)
    input  wire [8:0]  in_row,
    input  wire [15:0] in_frame,
    input  wire [7:0]  in_beatph,
    input  wire        in_beat,
    input  wire [7:0]  in_level,
    input  wire [7:0]  in_bars,
    input  wire [11:0] in_width,
    input  wire [8:0]  in_height,
    input  wire [9:0]  in_picw,
    input  wire        in_safe,
    // the brain's write port: 0 .. 767 program, 768 .. 1023 table, 1024 .. 1055 parameters, 1056 .. 1058 entries, 1059 control
    input  wire        wr_en,
    input  wire [10:0] wr_addr,
    input  wire [31:0] wr_data,
    // outputs (OUT 0 .. 31; the users take the ones they need)
    output reg  [23:0] o_start = 24'd0, o_du = 24'd65536, o_ddu = 24'd0, o_period = 24'd0,
    output reg  [23:0] o_fold = 24'd0, o_s = 24'd0, o_shift = 24'd0,
    output reg  [23:0] o_s0 = 24'd256, o_ds = 24'd0, o_dds = 24'd0,
    output reg  [23:0] o_srow = 24'd0, o_u0 = 24'd0, o_duc = 24'd65536, o_dvc = 24'd0,   // row: v0, u0, du, dv per cell
    output reg  [23:0] o_fetch = 24'd3,         // row: the fetch's repeat, bit 0 columns / 1 rows: 1 mirrored (seamless), 0 plain
    output reg  [23:0] o_cw = 24'd0, o_ch = 24'd0, o_cx = 24'd0, o_cy = 24'd0,   // row: the chamber (0: the whole picture)
    // the column list: OUT CL (40) / CLM append words to a new list (two banks of 128
    // words in the engine's list memory: the first word an event writes switches bank); when that event's program
    // ends, the bank and length are handed over (cl_bank / cl_n) and the engine takes them with each line's outputs
    // -- a list stays in force until a program writes another (a FRAME program can write one for the whole frame);
    // stopped (run 0): none
    output reg         cl_we = 1'b0,
    output reg  [8:0]  cl_wa = 9'd0,
    output reg  [23:0] cl_wd = 24'd0,
    output reg  [7:0]  cl_n = 8'd0,
    output reg         cl_bank = 1'b0,
    // the fetch list: OUT FL (41) / FLM append to a new one (256 .. 511 of the list memory,
    // the same writes), handed over when the program ends (fl_bank / fl_n); the row fetch takes it as it starts
    output reg  [7:0]  fl_n = 8'd0,
    output reg         fl_bank = 1'b0,
    output wire        busy,
    output reg         done_f = 1'b0, done_r = 1'b0, done_l = 1'b0,   // an event's program ended (a pulse)
    output reg  [15:0] icount = 16'd0           // instructions in the last event (diagnostics)
);
    // ---- memories ----
    reg  [31:0] mem [0:1023];                   // program 0 .. 767, table 768 .. 1023 (low 16 bits); two BSRAMs
    reg  [9:0]  ma = 10'd0;
    // a program's own table writes (state for many shapes): OUT TP (42) sets the
    // pointer, OUT TW (43) writes 24 bits there and steps it; TBL reads them back (24 bits)
    reg         tw_en = 1'b0;
    reg  [7:0]  tp = 8'd0, tp_w = 8'd0;
    reg  [23:0] tw_d = 24'd0;
    reg  [31:0] mq = 32'd0;
    always @(posedge clk) begin
        if (wr_en && !wr_addr[10]) mem[wr_addr[9:0]] <= wr_data;
        else if (tw_en) mem[{2'b11, tp_w}] <= {8'd0, tw_d};          // (a program's table write: OUT TW)
        mq <= mem[ma];
    end
    reg  [23:0] r [0:15];
    reg  [23:0] m [0:31];
    reg  [15:0] p [0:31];
    integer k;
    initial begin for (k = 0; k < 16; k = k + 1) r[k] = 24'd0; for (k = 0; k < 32; k = k + 1) begin m[k] = 24'd0; p[k] = 16'd0; end end
    reg  [9:0]  e_frame = 10'd0, e_row = 10'd0, e_line = 10'd0;
    reg         run = 1'b0;
    always @(posedge clk)
        if (wr_en && wr_addr[10]) begin
            if (wr_addr[8:5] == 4'd0) p[wr_addr[4:0]] <= wr_data[15:0];          // 1024 .. 1055
            else if (wr_addr[8:0] == 9'd32) e_frame <= wr_data[9:0];              // 1056
            else if (wr_addr[8:0] == 9'd33) e_row <= wr_data[9:0];                // 1057
            else if (wr_addr[8:0] == 9'd34) e_line <= wr_data[9:0];               // 1058
            else if (wr_addr[8:0] == 9'd35) run <= wr_data[0];                    // 1059
        end

    // ---- events ----
    reg  pf = 1'b0, pr = 1'b0, pl = 1'b0;       // pending
    reg         cl_wb = 1'b0;                   // the bank being written
    reg  [7:0]  cl_ptr = 8'd0;
    reg         cl_any = 1'b0;                  // this event has started a list
    reg         fl_wb = 1'b0, fl_any = 1'b0;   // (the fetch list's)
    reg  [7:0]  fl_ptr = 8'd0;
    reg  [23:0] lfsr = 24'hACE1;
    wire [23:0] lfsr_n = lfsr[0] ? ({1'b0, lfsr[23:1]} ^ 24'hE10000) : {1'b0, lfsr[23:1]};

    // ---- the machine ----
    localparam S_IDLE = 4'd0, S_FETCH = 4'd1, S_DEC = 4'd2, S_EXEC = 4'd3, S_TBL = 4'd4, S_TBL2 = 4'd5,
               S_MUL = 4'd6, S_DIV = 4'd7, S_WAIT = 4'd8, S_EX0 = 4'd9;
    reg  [3:0]  st = S_IDLE;
    reg  [23:0] wb = 24'd0;                     // the write-back (a clock after the result)
    reg         wbe = 1'b0;
    assign busy = (st != S_IDLE) || wbe;           // (a write-back still to land)
    reg  [9:0]  pc = 10'd0, link = 10'd0;
    reg  [31:0] ir = 32'd0;
    reg  [23:0] A = 24'd0, B = 24'd0;
    reg  [12:0] n = 13'd0;                      // instructions this event (stop at 8191: a runaway guard -- the clock budget, checked by tools/check_gp_progs.py, is the real limit)
    reg  [1:0]  ek = 2'd0;                      // the event running: 0 frame, 1 row, 2 line
    wire [4:0]  op  = ir[31:27];
    wire [3:0]  rd  = ir[26:23];
    wire [14:0] imm = ir[14:0];
    wire [23:0] simm = {{9{imm[14]}}, imm};
    wire [4:0]  sh  = imm[4:0];
    // (the signed compare A < B: q_lt, from the add / subtract below)
    // the sine (the shared quarter-wave table, amplitude 255)
    wire [14:0] sp;
    wire        sneg;
    turb_sin u_sin (.ph(A[15:0]), .amp(8'd1), .p(sp), .neg(sneg));    // (the table's value; x 255 and the sign next clock)
    // serial multiply / divide
    reg  [5:0]  cnt = 6'd0;
    reg  [1:0]  ph = 2'd0;                      // MUL: 0 multiply, 1 invert, 3 + 1 (two's complement in two
                                                //      steps: one in LUTs missed timing), 2 shift (also SHR / SAR);
                                                // DIV: 3 pre-shift (also SHL), 0 check, 1 divide, 2 result
    reg  [48:0] acc = 49'd0;                    // MUL: the product (then shifted)
    reg  [23:0] mb = 24'd0;                     // MUL: the multiplier's bits; DIV: |divisor|
    reg  [55:0] dd = 56'd0;                     // MUL: the multiplicand (shifted up); DIV: |dividend| << sh
    reg  [23:0] rem = 24'd0, qq = 24'd0;        // DIV: remainder, quotient
    reg         sgn = 1'b0;                     // the result is negative
    wire [23:0] absA = A[23] ? 24'd0 - A : A;
    wire [23:0] absB = B[23] ? 24'd0 - B : B;
    wire [24:0] dtry = {rem, dd[23]};                        // DIV: a restoring step
    wire [25:0] dsub = {1'b0, dtry} - {2'b00, mb};           // (its compare is the subtraction's sign: one chain)
    wire        dge  = !dsub[25];
    // DIV's overflow check, registered (mb -> the 32-bit compare -> wb's load is a critical path in the 2 x 2
    // build): ph 3's last clock leaves dd and mb as they are, so in ph 0 this is the check of their values
    reg         d_ovf = 1'b0;
    always @(posedge clk) d_ovf <= (mb == 24'd0 || dd[55:24] >= {8'd0, mb});
    wire [23:0] qsat = qq[23] ? 24'h7FFFFF : qq;
    // the ALU's parts, registered (S_EX0: in one clock A -> sine / compare -> result mux -> register file
    // misses 74.25 MHz by 4.8 ns)
    // (ADD and SUB share one add / subtract -- the ALUs' add-sub mode -- whose borrow is also the unsigned
    //  A < B of the compares, which subtract; SHL / SHR / SAR share one right shifter, SHL on the word reversed
    //  (reversed back in the result), SAR with sign fill. Each EX0 forms only its own instruction's result, which is
    //  all EXEC reads; with DIV's compare taken from its subtraction this saves ~240 cells)
    reg  [23:0] q_as = 24'd0, q_addi = 24'd0, q_absA = 24'd0, q_absB = 24'd0;
    reg  [6:0]  q_sm = 7'd0;                    // the sine table's value (x 255 in the result)
    reg  [23:0] q_sh = 24'd0;
    wire        as_sub = (op == 5'd4) || (op == 5'd12) || (op == 5'd13) || (op == 5'd23) || (op == 5'd24);
    wire [24:0] as25 = as_sub ? {1'b0, A} - {1'b0, B} : {1'b0, A} + {1'b0, B};
    // (the words reversed: wiring only)
    wire [23:0] A_rv = {A[0], A[1], A[2], A[3], A[4], A[5], A[6], A[7], A[8], A[9], A[10], A[11], A[12], A[13], A[14], A[15], A[16], A[17], A[18], A[19], A[20], A[21], A[22], A[23]};
    wire [23:0] q_sh_rv = {q_sh[0], q_sh[1], q_sh[2], q_sh[3], q_sh[4], q_sh[5], q_sh[6], q_sh[7], q_sh[8], q_sh[9], q_sh[10], q_sh[11], q_sh[12], q_sh[13], q_sh[14], q_sh[15], q_sh[16], q_sh[17], q_sh[18], q_sh[19], q_sh[20], q_sh[21], q_sh[22], q_sh[23]};
    wire [55:0] sh_x = {{32{op == 5'd11 && A[23]}}, (op == 5'd9) ? A_rv : A} >> sh;   // (32 fill bits: shifts up to 31)
    reg         q_lt = 1'b0, q_eq = 1'b0, q_sneg = 1'b0;
    wire [23:0] sin255 = {9'd0, q_sm, 8'd0} - {17'd0, q_sm};
    // the next instruction's address (EXEC issues its fetch: the compares are registered, so this is short)
    wire [9:0]  pc1 = pc + 1'b1;
    reg  [9:0]  npc;
    always @* begin
        case (op)
            5'd23: npc = q_lt ? imm[9:0] : pc1;
            5'd24: npc = !q_lt ? imm[9:0] : pc1;
            5'd25: npc = q_eq ? imm[9:0] : pc1;
            5'd26: npc = !q_eq ? imm[9:0] : pc1;
            5'd27, 5'd29: npc = imm[9:0];
            5'd30: npc = link;
            default: npc = pc1;
        endcase
    end
    // taken (a branch / jump: the prefetched pc + 1 is not the next -- a fetch, 4 clocks)
    wire        tk = (op == 5'd23 && q_lt) || (op == 5'd24 && !q_lt) || (op == 5'd25 && q_eq) || (op == 5'd26 && !q_eq) ||
                     op == 5'd27 || op == 5'd29 || op == 5'd30;
    // decode: the word fetched (mq), or the one kept across a TBL (nq); the write-back landing this clock bypassed
    reg  [31:0] nq = 32'd0;
    reg         use_nq = 1'b0;
    wire [31:0] dq = use_nq ? nq : mq;
    wire        byA = wbe && rd == dq[22:19], byB = wbe && rd == dq[18:15];
    // ALU results
    reg  [23:0] res;
    always @* begin
        case (op)
            5'd1:  res = simm;
            5'd2:  res = {imm[8:0], r[rd][14:0]};
            5'd3, 5'd4: res = q_as;
            5'd5:  res = q_addi;
            5'd6:  res = A & B;
            5'd7:  res = A | B;
            5'd8:  res = A ^ B;
            5'd9:  res = q_sh_rv;
            5'd10, 5'd11: res = q_sh;
            5'd12: res = q_lt ? A : B;
            5'd13: res = (!q_lt && !q_eq) ? A : B;
            5'd14: res = q_absA;
            5'd17: res = q_sneg ? 24'd0 - sin255 : sin255;
            default: res = 24'd0;
        endcase
    end
    // IN
    reg  [23:0] inv;
    always @* begin
        case (imm[5:0])
            6'd0:  inv = {12'd0, (ek == 2'd1) ? in_ry : in_y};
            6'd1:  inv = {15'd0, in_row};
            6'd2:  inv = {8'd0, in_frame};
            6'd3:  inv = lfsr_n;                            // (stepped, as the model's)
            6'd4:  inv = {16'd0, in_beatph};
            6'd5:  inv = {23'd0, in_beat};
            6'd6:  inv = {16'd0, in_level};
            6'd7:  inv = {16'd0, in_bars};
            6'd8:  inv = {12'd0, in_width};
            6'd9:  inv = {15'd0, in_height};
            6'd10: inv = {14'd0, in_picw};
            6'd11: inv = {23'd0, in_safe};
            default: inv = imm[5] ? {8'd0, p[imm[4:0]]} : 24'd0;
        endcase
    end

    reg  [3:0]  st_q = 4'd0;
    always @(posedge clk) begin
        st_q <= st;
        done_f <= 1'b0; done_r <= 1'b0; done_l <= 1'b0;
        if (st == S_IDLE && st_q != S_IDLE) begin done_f <= (ek == 2'd0); done_r <= (ek == 2'd1); done_l <= (ek == 2'd2); end
        if (st == S_IDLE && st_q != S_IDLE && cl_any) begin cl_n <= cl_ptr; cl_bank <= cl_wb; end   // (a new list handed over)
        if (st == S_IDLE && st_q != S_IDLE && fl_any) begin fl_n <= fl_ptr; fl_bank <= fl_wb; end
        if (!run) begin cl_n <= 8'd0; fl_n <= 8'd0; end
    end
    always @(posedge clk) begin
        wbe <= 1'b0;
        cl_we <= 1'b0;
        tw_en <= 1'b0;
        if (wbe) r[rd] <= wb;                                                       // (ir holds until the next DEC)
        if (ev_frame) pf <= 1'b1;
        if (ev_row)   pr <= 1'b1;
        if (ev_line)  pl <= 1'b1;
        if (rst) begin
            st <= S_IDLE; pf <= 1'b0; pr <= 1'b0; pl <= 1'b0;
        end else case (st)
        S_IDLE:
            if (run && (pf || pr || pl)) begin
                pc <= pf ? e_frame : pr ? e_row : e_line;
                ma <= pf ? e_frame : pr ? e_row : e_line;
                if (pf) pf <= 1'b0; else if (pr) pr <= 1'b0; else pl <= 1'b0;
                cl_ptr <= 8'd0; cl_any <= 1'b0; fl_ptr <= 8'd0; fl_any <= 1'b0;
                ek <= pf ? 2'd0 : pr ? 2'd1 : 2'd2;
                use_nq <= 1'b0;
                n <= 13'd0;
                st <= S_WAIT;
            end
        S_FETCH: begin ma <= pc; st <= S_WAIT; end   // (pc 10 bits: 0 .. 767)
        S_WAIT: st <= S_DEC;                                                        // (the word arrives)
        S_DEC: begin
                ir <= dq; A <= (byA) ? wb : r[dq[22:19]]; B <= (byB) ? wb : r[dq[18:15]];
                ma <= pc + 1'b1;                                            // (the next one's prefetch)
                use_nq <= 1'b0;
                st <= S_EX0;
            end
        S_EX0: begin
                q_as <= as25[23:0]; q_addi <= A + simm;
                q_lt <= (A[23] != B[23]) ? A[23] : as25[24]; q_eq <= (A == B);   // (q_lt: read only by the compares, as_sub)
                q_sm <= sp[6:0]; q_sneg <= sneg;
                q_absA <= absA; q_absB <= absB;
                q_sh <= sh_x[23:0];                                         // (the barrel shifter)
                st <= S_EXEC;
            end
        S_EXEC: begin
                n <= n + 1'b1;
                pc <= pc + 1'b1;
                ma <= npc;                                                  // (the next fetch; TBL overrides it)
                st <= (n + 1'b1 >= 13'd8191) ? S_IDLE : tk ? S_WAIT : S_DEC;     // (not taken: prefetched, 3 clocks)
                case (op)
                    5'd28: begin st <= S_IDLE; icount <= {3'd0, n + 1'b1}; end      // END
                    5'd1, 5'd2, 5'd3, 5'd4, 5'd5, 5'd6, 5'd7, 5'd8, 5'd9, 5'd10, 5'd11, 5'd12, 5'd13, 5'd14, 5'd17:
                        begin wb <= res; wbe <= 1'b1; end
                    5'd15: begin                                                    // MUL: |A| x |B|, a bit a clock
                            acc <= 49'd0; mb <= q_absB; dd <= {32'd0, q_absA}; sgn <= A[23] ^ B[23];
                            cnt <= 6'd24; ph <= 2'd0; st <= S_MUL;
                        end
                    5'd16: begin                                                    // DIV: (|A| << sh) / |B|
                            dd <= {32'd0, q_absA}; mb <= q_absB; sgn <= A[23] ^ B[23];
                            cnt <= {1'b0, sh}; ph <= 2'd3; st <= S_DIV;
                        end
                    5'd18: begin ma <= {2'b11, A[7:0]}; nq <= mq; st <= S_TBL; end     // TBL (768 + A; the next one kept)
                    5'd19: begin wb <= inv; wbe <= 1'b1; if (imm[5:0] == 6'd3) lfsr <= lfsr_n; end
                    5'd20: case (imm[5:0])                                          // OUT
                            6'd0: o_start <= A;  6'd1: o_du <= A;  6'd2: o_ddu <= A;  6'd3: o_period <= A;
                            6'd4: o_fold <= A;   6'd5: o_s <= A;   6'd6: o_shift <= A;
                            6'd7: o_s0 <= A;     6'd8: o_ds <= A;  6'd9: o_dds <= A;
                            6'd16: o_srow <= A;  6'd17: o_u0 <= A;  6'd18: o_duc <= A;  6'd19: o_dvc <= A;  6'd20: o_fetch <= A;  6'd21: o_cw <= A;  6'd22: o_ch <= A;  6'd23: o_cx <= A;  6'd24: o_cy <= A;
                            6'd40: if (!cl_ptr[7]) begin cl_we <= 1'b1; cl_wa <= {1'b0, cl_any ? cl_wb : ~cl_wb, cl_ptr[6:0]}; cl_wd <= A; cl_ptr <= cl_ptr + 1'b1; if (!cl_any) begin cl_wb <= ~cl_wb; cl_any <= 1'b1; end end
                            6'd42: tp <= A[7:0];
                            6'd43: begin tw_en <= 1'b1; tp_w <= tp; tw_d <= A; tp <= tp + 1'b1; end
                            6'd41: if (!fl_ptr[7]) begin cl_we <= 1'b1; cl_wa <= {1'b1, fl_any ? fl_wb : ~fl_wb, fl_ptr[6:0]}; cl_wd <= A; fl_ptr <= fl_ptr + 1'b1; if (!fl_any) begin fl_wb <= ~fl_wb; fl_any <= 1'b1; end end
                            default: ;
                        endcase
                    5'd21: begin wb <= m[imm[4:0]]; wbe <= 1'b1; end
                    5'd22: m[imm[4:0]] <= A;
                    5'd23: if (q_lt) pc <= imm[9:0];
                    5'd24: if (!q_lt) pc <= imm[9:0];
                    5'd25: if (q_eq) pc <= imm[9:0];
                    5'd26: if (!q_eq) pc <= imm[9:0];
                    5'd27: pc <= imm[9:0];
                    5'd29: begin link <= pc + 1'b1; pc <= imm[9:0]; end         // CALL (one level: the link)
                    5'd30: pc <= link;                                          // RET
                    5'd31: if (imm[5]) begin if (!fl_ptr[7]) begin cl_we <= 1'b1; cl_wa <= {1'b1, fl_any ? fl_wb : ~fl_wb, fl_ptr[6:0]}; cl_wd <= m[imm[4:0]]; fl_ptr <= fl_ptr + 1'b1; if (!fl_any) begin fl_wb <= ~fl_wb; fl_any <= 1'b1; end end end   // FLM (CLM imm[5]): m -> the fetch list
                           else begin if (!cl_ptr[7]) begin cl_we <= 1'b1; cl_wa <= {1'b0, cl_any ? cl_wb : ~cl_wb, cl_ptr[6:0]}; cl_wd <= m[imm[4:0]]; cl_ptr <= cl_ptr + 1'b1; if (!cl_any) begin cl_wb <= ~cl_wb; cl_any <= 1'b1; end end end   // CLM: m -> the column list
                    default: ;
                endcase
                if (op != 5'd28 && n + 1'b1 >= 13'd8191) icount <= 16'd8191;
            end
        S_TBL: st <= S_TBL2;                                                        // (the word arrives)
        S_TBL2: begin wb <= mq[23:0]; wbe <= 1'b1; use_nq <= 1'b1; st <= (n >= 13'd8191) ? S_IDLE : S_DEC; end
        S_MUL:
            if (ph == 2'd0) begin                                                   // shift-add steps: as many as |B| has
                if (mb[0]) acc <= acc + {1'b0, dd[47:0]};                       //  bits
                mb <= mb >> 1; dd <= dd << 1; cnt <= cnt - 1'b1;
                if (cnt == 6'd1 || mb[23:1] == 23'd0) ph <= 2'd1;
            end else if (ph == 2'd1) begin                                          // the sign: invert ...
                if (sgn) begin acc <= ~acc; dd <= 56'd1; mb <= 24'd1; end else mb <= 24'd0;
                ph <= 2'd3;
            end else if (ph == 2'd3) begin                                          // ... + 1 (the same adder); then sh shifts
                if (mb[0]) acc <= acc + {1'b0, dd[47:0]};
                cnt <= {1'b0, sh}; ph <= 2'd2;
            end else if (cnt != 6'd0) begin
                acc <= {acc[48], acc[48:1]}; cnt <= cnt - 1'b1;
            end else begin
                wb <= acc[23:0]; wbe <= 1'b1; st <= (n >= 13'd8191) ? S_IDLE : S_WAIT; ma <= pc;
            end
        S_DIV:
            if (ph == 2'd3) begin                                                   // sh left shifts
                if (cnt != 6'd0) begin dd <= {dd[54:0], 1'b0}; cnt <= cnt - 1'b1; end
                else ph <= 2'd0;
            end else if (ph == 2'd0) begin                                                   // overflow (or / 0): saturate
                if (d_ovf) begin
                    wb <= sgn ? 24'd0 - 24'h7FFFFF : 24'h7FFFFF; wbe <= 1'b1; st <= (n >= 13'd8191) ? S_IDLE : S_WAIT; ma <= pc;
                end else begin
                    rem <= dd[47:24]; qq <= 24'd0; cnt <= 6'd24; ph <= 2'd1;
                end
            end else if (ph == 2'd1) begin                                          // 24 restoring steps
                if (dge) begin rem <= dsub[23:0]; qq <= {qq[22:0], 1'b1}; end
                else begin rem <= dtry[23:0]; qq <= {qq[22:0], 1'b0}; end
                dd <= {dd[54:0], 1'b0}; cnt <= cnt - 1'b1;
                if (cnt == 6'd1) ph <= 2'd2;
            end else begin
                wb <= sgn ? 24'd0 - qsat : qsat; wbe <= 1'b1; st <= (n >= 13'd8191) ? S_IDLE : S_WAIT; ma <= pc;
            end
        default: st <= S_IDLE;
        endcase
    end
endmodule
