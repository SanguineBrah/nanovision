// Video timing generator. Defaults: CEA-861 1280x720 @ 60 Hz (74.25 MHz pixel clock).
module video_timing #(
    parameter H_ACTIVE = 1280,
    parameter H_FP     = 110,
    parameter H_SYNC   = 40,
    parameter H_BP     = 220,
    parameter V_ACTIVE = 720,
    parameter V_FP     = 5,
    parameter V_SYNC   = 5,
    parameter V_BP     = 20,
    parameter H_POL    = 1'b1,   // 1 = positive sync pulse
    parameter V_POL    = 1'b1
) (
    input  wire        clk,
    input  wire        rst,
    output reg  [11:0] x,        // pixel column (valid when de = 1)
    output reg  [11:0] y,        // pixel row
    output reg         de,
    output reg         hsync,
    output reg         vsync,
    output reg         frame_start  // one-cycle pulse at the first pixel of a frame
);
    localparam H_TOTAL = H_ACTIVE + H_FP + H_SYNC + H_BP;
    localparam V_TOTAL = V_ACTIVE + V_FP + V_SYNC + V_BP;

    reg [11:0] hc, vc;

    always @(posedge clk) begin
        if (rst) begin
            hc <= 0;
            vc <= 0;
        end else if (hc == H_TOTAL - 1) begin
            hc <= 0;
            vc <= (vc == V_TOTAL - 1) ? 12'd0 : vc + 1'b1;
        end else begin
            hc <= hc + 1'b1;
        end
    end

    // CEA-861 lines begin at the hsync leading edge (hc = H_ACTIVE + H_FP), and in progressive
    // modes the vsync edges coincide with it. vcs is the line number counted that way.
    localparam HS_START = H_ACTIVE + H_FP;
    wire [11:0] vcs = (hc < HS_START) ? vc : (vc == V_TOTAL - 1) ? 12'd0 : vc + 1'b1;

    // Registered outputs (all aligned with each other)
    always @(posedge clk) begin
        x           <= hc;
        y           <= vc;
        de          <= (hc < H_ACTIVE) && (vc < V_ACTIVE);
        hsync       <= ((hc >= H_ACTIVE + H_FP) && (hc < H_ACTIVE + H_FP + H_SYNC)) ? H_POL : ~H_POL;
        vsync       <= ((vcs >= V_ACTIVE + V_FP) && (vcs < V_ACTIVE + V_FP + V_SYNC)) ? V_POL : ~V_POL;
        frame_start <= (hc == 0) && (vc == 0);
    end
endmodule
