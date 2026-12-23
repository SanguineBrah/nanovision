// External-control port (unused in this release): a second serial link for a control-panel
// microcontroller (e.g. a Raspberry Pi Pico reading knobs, faders and buttons), separate from the
// brain's link (uart_rx / uart_tx). Same 4-byte protocol as ctrl_regs, 8N1:
//
//   'W' a hi lo   panel input. a < NREGS: also written straight into the register file (so a panel
//                 works without a brain, e.g. with the full bitstream; with a brain the next frame
//                 adopts it). Every write, any address, is queued for the brain: addresses the
//                 register file lacks (0x60..0x6F) are macros / actions the brain defines (next
//                 look, freeze, tap tempo, intensity, ...). No reply.
//   'F' f hi lo   set one setting by its field number f (0..255, numbered by the brain: many
//                 registers hold several settings, and the panel cannot read them back, so the
//                 brain does the read-modify-write). Queued only. No reply.
//   'R' a 0 0     -> 'r' a hi lo: mailbox word a[3:0] -- 16 words the brain writes (host writes to
//                 0x70..0x7F) for the panel's LEDs / displays: what goes there is firmware's choice.
//
// To the brain, two status words:
//   q_head: [15] a panel is connected (a byte in the last ~1.5 s), [14] queue overflowed since the
//           last pop, [13] the front entry is a field ('F'), [12:8] entries waiting (0..16),
//           [7:0] the front entry's address / field number
//   q_data: the front entry's value; reading it pops the entry (q_pop).
// Queue: 16 entries, oldest first; when full, new ones are dropped (and [14] set). A panel should
// send only changes, at most ~16 per frame (it is drained once per frame).
module panel #(
    parameter CLK_HZ = 74250000,
    parameter BAUD   = 115200,
    parameter NREGS  = 89,
    // presence counts `tick` pulses (top.v: one per video frame) when non-zero: the number of
    // ticks without a byte after which the panel counts as gone; 0 counts clocks (1.5 s)
    parameter PRESENT_TICKS = 0
) (
    input  wire        clk,
    input  wire        tick,
    input  wire        rx,
    output wire        tx,
    // straight write into the register file (held until taken)
    output reg         pw_en = 1'b0,
    output reg  [6:0]  pw_addr = 7'd0,
    output reg  [15:0] pw_data = 16'd0,
    input  wire        pw_ack,
    // mailbox writes (host / brain side)
    input  wire        mb_we,
    input  wire [3:0]  mb_addr,
    input  wire [15:0] mb_data,
    // queue to the brain
    input  wire        q_pop,
    output wire [15:0] q_head,
    output wire [15:0] q_data,
    output wire        present
);
    wire [7:0] rx_data;
    wire       rx_valid;
    uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_rx (.clk(clk), .rx(rx), .data(rx_data), .valid(rx_valid));
    reg  [7:0] tx_data = 8'd0;
    reg        tx_start = 1'b0;
    wire       tx_busy;
    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_tx (.clk(clk), .data(tx_data), .start(tx_start), .busy(tx_busy), .tx(tx));

    // ---- mailbox
    reg [15:0] mb [0:15];
    integer i;
    initial for (i = 0; i < 16; i = i + 1) mb[i] = 16'h0000;
    always @(posedge clk) if (mb_we) mb[mb_addr] <= mb_data;

    // ---- queue (LUT RAM)
    reg [24:0] qm [0:15];                // {field, address, value}
    initial for (i = 0; i < 16; i = i + 1) qm[i] = 25'd0;
    reg [3:0]  q_w = 4'd0, q_r = 4'd0;
    reg [4:0]  q_n = 5'd0;
    reg        q_ovf = 1'b0;
    wire [24:0] q_front = qm[q_r];

    // ---- presence
    localparam integer PRESENT_N = PRESENT_TICKS ? PRESENT_TICKS : CLK_HZ + CLK_HZ / 2;
    localparam integer PW_ = $clog2(PRESENT_N + 1);
    reg [PW_-1:0] quiet = PRESENT_N;
    wire       p_adv = PRESENT_TICKS ? tick : 1'b1;
    assign present = quiet < PRESENT_N;

    assign q_head = {present, q_ovf, q_front[24], q_n, q_front[23:16]};
    assign q_data = q_front[15:0];

    // ---- protocol
    localparam integer TIMEOUT = CLK_HZ / 500;     // 2 ms: a half command is dropped
    localparam integer IW = $clog2(TIMEOUT + 2);   // idle stops at TIMEOUT + 1
    reg [1:0]  idx = 2'd0;
    reg [7:0]  cmd = 8'd0, addr = 8'd0, hi = 8'd0;
    reg [IW-1:0] idle = {IW{1'b0}};
    reg [31:0] reply = 32'd0;
    reg [1:0]  rs = 2'd0, rb = 2'd0;
    // a complete 'W' / 'F' command goes straight into the queue (in the clock its last byte arrives)
    wire        q_push = rx_valid && idx == 2'd3 && (cmd == "W" || cmd == "F");
    wire [24:0] q_in   = {cmd == "F", addr, hi, rx_data};

    always @(posedge clk) begin
        tx_start <= 1'b0;
        if (rx_valid) quiet <= {PW_{1'b0}}; else if (quiet != PRESENT_N && p_adv) quiet <= quiet + 1'b1;
        if (pw_ack) pw_en <= 1'b0;

        if (rx_valid) begin
            idle <= {IW{1'b0}};
            case (idx)
                2'd0: begin cmd <= rx_data; idx <= (rx_data == "W" || rx_data == "R" || rx_data == "F") ? 2'd1 : 2'd0; end
                2'd1: begin addr <= rx_data; idx <= 2'd2; end
                2'd2: begin hi <= rx_data; idx <= 2'd3; end
                default: begin
                    idx <= 2'd0;
                    if (cmd == "W" || cmd == "F") begin
                        if (cmd == "W" && addr < NREGS) begin
                            // (a write still waiting is overtaken: a panel sends 4 bytes per ~350 us,
                            // the register file takes one in a few clocks)
                            pw_en <= 1'b1; pw_addr <= addr[6:0]; pw_data <= {hi, rx_data};
                        end
                    end else if (rs == 2'd0) begin
                        reply <= {"r", addr, mb[addr[3:0]]};
                        rb <= 2'd0; rs <= 2'd1;
                    end
                end
            endcase
        end else if (idx != 0) begin
            idle <= idle + 1'b1;
            if (idle == TIMEOUT) idx <= 2'd0;
        end

        // queue: push and pop may coincide
        if (q_push && q_n != 5'd16) begin qm[q_w] <= q_in; q_w <= q_w + 1'b1; end
        if (q_push && q_n == 5'd16) q_ovf <= 1'b1;
        if (q_pop && q_n != 5'd0) begin q_r <= q_r + 1'b1; q_ovf <= 1'b0; end
        q_n <= q_n + ((q_push && q_n != 5'd16) ? 5'd1 : 5'd0) - ((q_pop && q_n != 5'd0) ? 5'd1 : 5'd0);

        // reply, one byte at a time
        case (rs)
            2'd1: if (!tx_busy && !tx_start) begin
                      tx_data <= reply[31:24]; tx_start <= 1'b1;
                      reply <= {reply[23:0], 8'h00}; rs <= 2'd2;
                  end
            2'd2: if (tx_busy) begin rb <= rb + 1'b1; rs <= (rb == 2'd3) ? 2'd0 : 2'd1; end
            default: ;
        endcase
    end
endmodule
