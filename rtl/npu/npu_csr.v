`timescale 1ns / 1ps

module npu_csr(
    input clk, rst,
    input npu_done,
    input done_clr,
    output reg [31:0] status
    );

    always @(posedge clk) begin
        if(rst) begin
            status <= 32'd0;
        end
        else begin
            if(done_clr) begin
                status[0] <= 1'd0;
            end
            if(npu_done) begin
                status[0] <= 1'd1;
            end
        end
    end
endmodule
