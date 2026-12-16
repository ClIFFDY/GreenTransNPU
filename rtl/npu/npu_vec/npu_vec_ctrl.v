`timescale 1ns / 1ps

module npu_vec_ctrl(
    input clk, rst,
    // ==================== CSR access from top ====================
    input ctrl_we,
    input [127:0] ctrl_wdata,
    // ==================== feedback from calc/top ====================
    input calc_done,
    input out_read_done,
    // ==================== state / control outputs ====================
    output reg [1:0] state,
    output reg [1:0] op,
    output reg [2:0] flags,
    output reg calc_start
    );

    localparam ST_IDLE = 2'd0;
    localparam ST_RUN  = 2'd1;
    localparam ST_DONE = 2'd2;

    // op bit meaning (latched from ctrl_wdata[4:3] on start):
    // op = 2'd0 : VEC_LAYERNORM
    // op = 2'd1 : VEC_SOFTMAX
    // flags bit meaning (latched from ctrl_wdata[2:0] on start):
    // flags[0] = res_en : 1 = add h_res_in residual in layernorm block 1
    // flags[1] = a_en   : 1 = shift q_in left by a_in in layernorm block 1
    // flags[2] = b_en   : 1 = shift y right by b_in for q_out in layernorm block 7

    always @(posedge clk) begin
        if(rst) begin
            state <= ST_IDLE;
            op <= 2'd0;
            flags <= 3'd0;
            calc_start <= 1'b0;
        end
        else begin
            calc_start <= 1'b0;
            case(state)
                ST_IDLE: begin
                    if(ctrl_we) begin
                        op <= ctrl_wdata[4:3];
                        flags <= ctrl_wdata[2:0];
                        calc_start <= 1'b1;
                        state <= ST_RUN;
                    end
                end
                ST_RUN: begin
                    if(calc_done) begin
                        state <= ST_DONE;
                    end
                end
                ST_DONE: begin
                    if(out_read_done) begin
                        state <= ST_IDLE;
                    end
                end
                default: begin
                    state <= ST_IDLE;
                end
            endcase
        end
    end
endmodule
