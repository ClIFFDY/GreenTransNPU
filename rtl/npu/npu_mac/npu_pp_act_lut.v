`timescale 1ns / 1ps

module npu_pp_act_lut(
    input clk,
    input we,
    input [5:0] waddr,
    input [31:0] wdata,
    input [7:0] index,
    output reg [7:0] q_lut
    );

    reg [7:0] mem [0:255];

    always @(posedge clk) begin
        if(we) begin
            mem[{waddr, 2'd0}] <= wdata[7:0];
            mem[{waddr, 2'd1}] <= wdata[15:8];
            mem[{waddr, 2'd2}] <= wdata[23:16];
            mem[{waddr, 2'd3}] <= wdata[31:24];
        end
    end

    always @(*) begin
        q_lut = mem[index];
    end
endmodule
