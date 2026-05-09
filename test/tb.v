// SPDX-License-Identifier: Apache-2.0
//
// tb.v — testbench wrapper for tt_um_grammartile, used by cocotb.
//
// The actual test logic lives in test.py. This file only provides
// a top-level Verilog module that cocotb can attach to.

`default_nettype none
`timescale 1ns / 1ps

module tb ();

    // dump waveforms for post-mortem
    initial begin
        $dumpfile("tb.vcd");
        $dumpvars(0, tb);
        #1;
    end

    reg        clk;
    reg        rst_n;
    reg        ena;
    reg  [7:0] ui_in;
    reg  [7:0] uio_in;
    wire [7:0] uo_out;
    wire [7:0] uio_out;
    wire [7:0] uio_oe;

`ifdef GL_TEST
    wire VPWR = 1'b1;
    wire VGND = 1'b0;
`endif

    tt_um_grammartile user_project (
`ifdef GL_TEST
        .VPWR (VPWR),
        .VGND (VGND),
`endif
        .ui_in   (ui_in),
        .uo_out  (uo_out),
        .uio_in  (uio_in),
        .uio_out (uio_out),
        .uio_oe  (uio_oe),
        .ena     (ena),
        .clk     (clk),
        .rst_n   (rst_n)
    );

endmodule
