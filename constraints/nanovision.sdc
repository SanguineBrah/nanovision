create_clock -name clk27 -period 37.037 -waveform {0 18.518} [get_ports {clk27}]
create_clock -name clk_ser -period 2.694 [get_nets {clk_ser}]
create_clock -name clk_pix -period 13.468 [get_nets {clk_pix}]
set_clock_groups -asynchronous -group [get_clocks {clk27}] -group [get_clocks {clk_ser clk_pix}]

// Control registers (ctrl_regs.v) change only when a UART command arrives -- a few times a second
// at most -- so paths starting at them need not complete in one pixel clock (worst case after a
// write: one clock of the old value downstream).
set_false_path -from [get_regs {u_ctrl/g_reg*}]
// The SDRAM read-capture setting chosen by calibration (sdram_cal.v best, ok) is written once at the
// end of a calibration run and then stays put: paths from it may take several clocks (at worst one
// read right after it changes is captured with the old setting).
set_multicycle_path -from [get_regs {u_cal/best* u_cal/ok*}] -setup -end 4
set_multicycle_path -from [get_regs {u_cal/best* u_cal/ok*}] -hold -end 3
