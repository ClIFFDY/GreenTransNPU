`timescale 1ns / 1ps

module npu_ctrl(
    input clk, rst,
    input start,
    input [15:0] arr_done,
    input [511:0] result_4,
    output reg [5:0] raddr,
    output reg arr_rst,
    output reg [511:0] c_reg,
    output reg done
    );

    localparam IDLE = 2'd0,
               RUN  = 2'd1;

    reg [1:0] state;

    always @(posedge clk) begin
        if(rst) begin
            state <= IDLE;
            raddr <= 6'd0;
            arr_rst <= 1'd1;
            c_reg <= 512'd0;
            done <= 1'd0;
        end
        else if(state == IDLE) begin
            arr_rst <= 1'd1;
            raddr <= 6'd0;
            done <= 1'd0;
            if(start) begin
                arr_rst <= 1'd0;
                raddr <= 6'd1;
                state <= RUN;
            end
        end
        else begin
            if(arr_done == 16'hffff) begin
                c_reg <= result_4;
                arr_rst <= 1'd1;
                raddr <= 6'd0;
                done <= 1'd1;
                state <= IDLE;
            end
            else begin
                raddr <= raddr + 6'd1;
            end
        end
    end
endmodule
