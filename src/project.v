/*
 * Copyright (c) 2024 Your Name
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module tt_um_example (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

    // ui_in[2:0] will be x_select, ui_in[5:3] will be y_select
    // ui_in[6] will be write_enable and ui_in[7] will be
    // to_write.
    // uio will all be unused.
    // uo_out[0] will be state_output, uo_out[1] will be open.
    
    wire [7:0] x_select;
    assign x_select = 8'b00000001 << ui_in[2:0];

    wire [7:0] y_select;
    assign y_select = 8'b00000001 << ui_in[5:3];

    wire write_enable;
    wire to_write;
    assign write_enable = ui_in[6];
    assign to_write = ui_in[7];

    assign pause = uio_in[0];

    assign uo_out[7:2] = 0;
    wire state_output;
    wire open;
    assign uo_out[0] = state_output;
    assign uo_out[1] = open;

    wire rst;
    assign rst = !rst_n;

    wire pause;

    Square comway(rst, clk, x_select, y_select, write_enable, to_write, state_output, open, pause);

    // All output pins must be assigned. If not used, assign to 0.
    assign uio_out = 0; // unused, tie.
    assign uio_oe  = 0; // all uios are input

    // List all unused inputs to prevent warnings
    wire _unused = &{ena, clk, rst_n, 1'b0};

endmodule
