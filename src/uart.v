// 8N1 UART transmitter and receiver.
// Bit-time counters: the comparison uses the counter's own increment (cnt + 1 == DIV instead of
// cnt == DIV - 1: no separate subtractor for a variable divider), and a fixed divider gets a
// counter only as wide as it needs (10 bits at 74.25 MHz / 115200 instead of 16).

module uart_tx #(
    parameter CLK_HZ = 27000000,
    parameter BAUD   = 115200,
    parameter VARDIV = 0          // 1: the bit time is the `div` input (clocks), else CLK_HZ / BAUD
) (
    input  wire       clk,
    input  wire [15:0] div,
    input  wire [7:0] data,
    input  wire       start,
    output reg        busy = 1'b0,
    output reg        tx = 1'b1
);
    // (the transmitter counts down from DIV - 1 to 0: a zero test instead of an increment-and-compare
    // in one clock -- that path misses 74.25 MHz on a nearly full chip. DIV - 1 is
    // registered: change the divider only while idle)
    localparam integer DIVC = CLK_HZ / BAUD;
    localparam integer CW   = VARDIV ? 16 : $clog2(DIVC + 1);
    wire [CW-1:0] DIV = VARDIV ? div[CW-1:0] : DIVC;
    reg  [CW-1:0] dm1 = {CW{1'b0}};
    reg  [CW-1:0] cnt = {CW{1'b0}};
    reg [3:0]  n = 4'd0;
    reg [8:0]  sh = 9'h1FF;     // remaining data bits followed by the stop bit
    always @(posedge clk) begin
        dm1 <= DIV - 1'b1;
        if (!busy) begin
            tx <= 1'b1;
            if (start) begin sh <= {1'b1, data}; tx <= 1'b0; busy <= 1'b1; cnt <= dm1; n <= 4'd0; end
        end else if (cnt == {CW{1'b0}}) begin
            cnt <= dm1;
            if (n == 4'd9) begin busy <= 1'b0; tx <= 1'b1; end
            else begin tx <= sh[0]; sh <= {1'b1, sh[8:1]}; n <= n + 1'b1; end
        end else begin
            cnt <= cnt - 1'b1;
        end
    end
endmodule

// Receiver: synchronises rx, finds the start bit's falling edge, samples each bit mid-way.
// `valid` pulses for one clock with `data` when a byte with a good stop bit arrives.
module uart_rx #(
    parameter CLK_HZ = 27000000,
    parameter BAUD   = 115200,
    parameter VARDIV = 0          // as uart_tx (change it only while no byte is arriving)
) (
    input  wire       clk,
    input  wire [15:0] div,
    input  wire       rx,
    output reg  [7:0] data = 8'd0,
    output reg        valid = 1'b0
);
    localparam integer DIVC = CLK_HZ / BAUD;
    localparam integer CW   = VARDIV ? 16 : $clog2(DIVC + 1);
    wire [CW-1:0] DIV = VARDIV ? div[CW-1:0] : DIVC;
    reg [2:0]  sync = 3'b111;
    reg        busy = 1'b0;
    reg [CW-1:0] cnt = {CW{1'b0}};
    wire [CW-1:0] cnt_n = cnt + 1'b1;
    reg [3:0]  n = 4'd0;
    reg [7:0]  sh = 8'd0;
    wire       r = sync[2];

    always @(posedge clk) begin
        sync  <= {sync[1:0], rx};
        valid <= 1'b0;
        if (!busy) begin
            if (!r) begin busy <= 1'b1; cnt <= DIV >> 1; n <= 4'd0; end   // start bit: go to its middle
        end else if (cnt_n == DIV) begin
            cnt <= {CW{1'b0}};
            if (n == 4'd0) begin
                if (r) busy <= 1'b0;                      // glitch, not a real start bit
                n <= 4'd1;
            end else if (n <= 4'd8) begin
                sh <= {r, sh[7:1]};
                n  <= n + 1'b1;
            end else begin
                busy <= 1'b0;
                if (r) begin data <= sh; valid <= 1'b1; end   // good stop bit
            end
        end else begin
            cnt <= cnt_n;
        end
    end
endmodule
