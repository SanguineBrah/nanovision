// UART-controlled parameter registers (register map: wiki Register-Map).
//
// Commands are 4 bytes:  'W' addr hi lo   write 16-bit register `addr` (0..NREGS-1)
//                        'R' addr  x  x   read: replies 'r' addr hi lo
//                        'B'  x  hi lo   baud: replies 'b' 0 hi lo at the current rate, then
//                                        bit time = {hi, lo} clocks (0 or < 16: back to BAUD)
//                        'S'  x  hi lo   samples: replies 's' drops khi klo, then k = min({hi, lo},
//                                        available) samples of the stream port (audio_tap.v),
//                                        2 bytes each, high byte first
// Addresses 0x80.. read the read-only `status` words. A gap of more than ~2 ms between bytes
// discards a partial command, so the host can always resynchronise. Fallback: at any rate other
// than BAUD, ~2 s without a complete command returns the link to BAUD (a host that lost the fast
// link, or restarted, finds the board at BAUD again).
module ctrl_regs #(
    parameter CLK_HZ   = 74250000,
    parameter BAUD     = 115200,
    parameter NREGS    = 32,
    parameter NSTATUS  = 8,
    parameter [16*NREGS-1:0] DEFAULTS = 0,
    parameter [16*NREGS-1:0] MASK = {16*NREGS{1'b1}},  // bits that exist in the fabric (others are 0 in `regs`, no
                                                         //  flip-flops; host reads return all 16 bits from the shadow)
    // the ~2 s fallback counts `tick` pulses (top.v: one per video frame) when non-zero: the number
    // of ticks; 0 counts clocks (CLK_HZ * 2) and ignores `tick`
    parameter QUIET_TICKS = 0
) (
    input  wire                    clk,
    input  wire                    rx,
    output wire                    tx,
    input  wire                    tick,
    output wire [16*NREGS-1:0]     regs,
    input  wire [16*NSTATUS-1:0]   status,
    output reg                     wr_stb = 1'b0,    // one-clock pulse after a write
    output wire [7:0]              wr_addr,
    output wire [15:0]             wr_data,          // the value written (valid with wr_stb)
    // external-control writes (panel.v), taken when the host is not writing; they also pulse wr_stb,
    // as a host write does
    input  wire                    pw_en,
    input  wire [6:0]              pw_addr,
    input  wire [15:0]             pw_data,
    output wire                    pw_ack,
    // one-clock pulse when a host read's reply has been formed (reads with side effects: the
    // external-control queue pops when its data word is read)
    output reg                     rd_stb = 1'b0,
    output reg  [7:0]              rd_addr = 8'd0,
    output reg                     host_rx = 1'b0,   // a byte arrived from the host
    // sample stream ('S'): samples waiting, the oldest one, take it (tie sm_avail to 0 if unused)
    input  wire [11:0]             sm_avail,
    input  wire [15:0]             sm_q,
    input  wire [7:0]              sm_drops,          // samples the stream lost (wraps)
    output reg                     sm_pop = 1'b0
);
    wire [7:0] rx_data;
    wire       rx_valid;
    localparam [15:0] DIV0 = CLK_HZ / BAUD;
    reg  [15:0] div = DIV0, div_new = DIV0;
    reg         div_pend = 1'b0;
    localparam integer QUIET = QUIET_TICKS ? QUIET_TICKS : CLK_HZ * 2;   // fallback after ~2 s without a command
    localparam integer QW    = $clog2(QUIET + 1);
    reg  [QW-1:0] quiet = {QW{1'b0}};
    wire        q_adv = QUIET_TICKS ? tick : 1'b1;
    uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .VARDIV(1)) u_rx (.clk(clk), .div(div), .rx(rx), .data(rx_data), .valid(rx_valid));

    reg  [7:0] tx_data = 8'd0;
    reg        tx_start = 1'b0;
    wire       tx_busy;
    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .VARDIV(1)) u_tx (.clk(clk), .div(div), .data(tx_data), .start(tx_start), .busy(tx_busy), .tx(tx));

    localparam integer TIMEOUT = CLK_HZ / 500;     // 2 ms
    localparam integer IW      = $clog2(TIMEOUT + 2);   // idle stops at TIMEOUT + 1
    reg [1:0]  idx = 2'd0;
    reg [7:0]  cmd = 8'd0, addr = 8'd0, hi = 8'd0;
    reg [IW-1:0] idle = {IW{1'b0}};

    // reply: 4 bytes. rs: 0 idle, 1 form the reply (the read mux has settled), 2 send next byte,
    //                 3 wait for the transmitter, 5 the next 'S' sample
    reg [31:0] reply = 32'd0;
    reg [2:0]  rs = 3'd0;
    reg [1:0]  rb = 2'd0;
    reg [11:0] sk = 12'd0;                 // 'S': samples still to send

    // read-back: control registers from a block RAM shadow copy (written with every register
    // write; holds all 16 bits, the masked-off ones included), status words through a mux
    wire [7:0]  ma = addr;

    // one write port shared by the host and panel.v (host first), registered
    // once so the command decode is not in the same clock as the register enables. The same
    // registers drive wr_addr / wr_data (a host write to any address, or a panel.v write).
    wire        h_we = rx_valid && idx == 2'd3 && cmd == "W";   // host write, any address
    wire        u_we = h_we && addr < NREGS;
    assign      pw_ack = pw_en && !h_we && pw_addr < NREGS;
    wire        w_en = u_we || pw_ack;
    wire [7:0]  w_a  = h_we ? addr : {1'b0, pw_addr};
    wire [15:0] w_d  = h_we ? {hi, rx_data} : pw_data;
    reg         w_en_r = 1'b0;
    reg  [7:0]  w_a_r = 8'd0;
    reg  [15:0] w_d_r = 16'd0;
    assign wr_addr = w_a_r;
    assign wr_data = w_d_r;
    // one register per address; bits outside MASK are constant 0 (their flip-flops have no loads
    // and are removed)
    genvar gi;
    generate for (gi = 0; gi < NREGS; gi = gi + 1) begin : g_reg
        reg [15:0] q = DEFAULTS[gi*16 +: 16] & MASK[gi*16 +: 16];
        always @(posedge clk) if (w_en_r && w_a_r[6:0] == gi) q <= w_d_r;
        assign regs[gi*16 +: 16] = q & MASK[gi*16 +: 16];
    end endgenerate
    reg  [15:0] shadow [0:127];
    reg  [15:0] sh_q = 16'd0, st_q = 16'd0;
    reg         ma_st = 1'b0;
    integer si;
    initial for (si = 0; si < 128; si = si + 1) shadow[si] = (si < NREGS) ? DEFAULTS[si*16 +: 16] : 16'h0000;
    always @(posedge clk) begin
        if (w_en_r) shadow[w_a_r[6:0]] <= w_d_r;
        sh_q  <= shadow[ma[6:0]];
        st_q  <= (ma[6:0] < NSTATUS) ? status[ma[6:0] * 16 +: 16] : 16'h0000;
        ma_st <= ma[7];
    end
    wire [15:0] rd_val = ma_st ? st_q : sh_q;
    wire [31:0] reply0 = (cmd == "B") ? {"b", 8'd0, div_new} : (cmd == "S") ? {"s", sm_drops, 4'd0, sk} :
                         {"r", addr, rd_val};

    always @(posedge clk) begin
        wr_stb   <= h_we || pw_ack;
        rd_stb   <= 1'b0;
        tx_start <= 1'b0;
        sm_pop   <= 1'b0;
        host_rx  <= rx_valid;
        w_en_r <= w_en; w_a_r <= w_a; w_d_r <= w_d;

        if (rx_valid) begin
            idle <= {IW{1'b0}};
            case (idx)
                2'd0: begin cmd <= rx_data; idx <= (rx_data == "W" || rx_data == "R" || rx_data == "B" || rx_data == "S") ? 2'd1 : 2'd0; end
                2'd1: begin addr <= rx_data; idx <= 2'd2; end
                2'd2: begin hi <= rx_data; idx <= 2'd3; end
                default: begin
                    idx <= 2'd0;
                    if (cmd != "W" && rs == 3'd0) begin
                        rs <= 3'd1;                // reply formed two clocks later (read mux registered)
                        if (cmd == "S")
                            sk <= ({hi, rx_data} > {4'd0, sm_avail}) ? sm_avail : {hi[3:0], rx_data};
                        if (cmd == "B") begin
                            div_new  <= ({hi, rx_data} < 16'd16) ? DIV0 : {hi, rx_data};
                            div_pend <= 1'b1;
                        end
                    end
                end
            endcase
        end else if (idx != 0) begin
            idle <= idle + 1'b1;
            if (idle == TIMEOUT) idx <= 2'd0;
        end

        // transmit the reply one byte at a time
        case (rs)
            3'd1: begin reply <= reply0; rb <= 2'd0; rs <= 3'd2; rd_stb <= (cmd == "R"); rd_addr <= addr; end
            // 'S': the next sample, two bytes (sm_q is settled: the last pop was a byte time ago)
            3'd5: begin reply <= {sm_q, 16'h0000}; sm_pop <= 1'b1; sk <= sk - 1'b1; rb <= 2'd2; rs <= 3'd2; end
            3'd2: if (!tx_busy && !tx_start) begin
                      tx_data <= reply[31:24]; tx_start <= 1'b1;
                      reply <= {reply[23:0], 8'h00}; rs <= 3'd3;
                  end
            3'd3: if (tx_busy) begin rb <= rb + 1'b1; rs <= (rb != 2'd3) ? 3'd2 : (cmd == "S" && sk != 0) ? 3'd5 : 3'd0; end
            default: ;
        endcase

        // the rate changes once the reply has gone out (the last byte started and finished)
        if (div_pend && rs == 3'd0 && !tx_busy && !tx_start) begin div <= div_new; div_pend <= 1'b0; end
        // fallback to BAUD after a quiet spell at another rate
        if (rx_valid && idx == 2'd3) quiet <= {QW{1'b0}};
        else if (div != DIV0) begin
            if (quiet == QUIET) begin div <= DIV0; quiet <= {QW{1'b0}}; end
            else if (q_adv) quiet <= quiet + 1'b1;
        end else quiet <= {QW{1'b0}};
    end
endmodule
