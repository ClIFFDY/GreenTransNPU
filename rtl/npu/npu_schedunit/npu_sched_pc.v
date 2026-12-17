`timescale 1ns / 1ps

module npu_sched_pc(
    input clk, rst,
    input load,
    input [7:0] load_pc,
    input [7:0] next_pc,
    output reg [7:0] pc
    );

    always @(posedge clk) begin
        if(rst) begin
            pc <= 8'd0;
        end
        else if(load) begin
            pc <= load_pc;
        end
        else begin
            pc <= next_pc;
        end
    end
endmodule
