`timescale 1ns / 1ps

module npu_buffer_ab(
    input clk, rst,
    input we,
    input [5:0] waddr,
    input [31:0] wdata,
    input [5:0] raddr,
    output reg [31:0] rdata
    );

    (* ram_style = "block" *) reg [31:0] mem [0:63];

    always @(posedge clk) begin
        if(rst) begin
            rdata <= 32'd0;
        end
        else begin
            if(we) begin
                mem[waddr] <= wdata;
            end
            rdata <= mem[raddr];
        end
    end
endmodule
