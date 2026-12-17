`timescale 1ns / 1ps

module npu_sched_regfile(
    input clk, rst,
    // ==================== task bank select / clear ====================
    input [1:0] task_sel,
    input [3:0] bank_clear,
    // ==================== write port ====================
    input we,
    input [2:0] waddr,
    input [31:0] wdata,
    // ==================== 3 combinational read ports ====================
    input [2:0] rd0_addr,
    input [2:0] rd1_addr,
    input [2:0] rd2_addr,
    output reg [31:0] rd0_data,
    output reg [31:0] rd1_data,
    output reg [31:0] rd2_data
    );

    // 4 task banks x 8 GPRs = 32 x 32b.
    // Address = {task_id[1:0], reg_idx[2:0]}, and reg_idx 0 is read-only zero.
    reg [31:0] regs [0:31];
    integer i;

    always @(*) begin
        if(rst) begin
            rd0_data = 32'd0;
            rd1_data = 32'd0;
            rd2_data = 32'd0;
        end
        else begin
            if(rd0_addr == 3'd0) begin
                rd0_data = 32'd0;
            end
            else begin
                rd0_data = regs[{task_sel, rd0_addr}];
            end
            if(rd1_addr == 3'd0) begin
                rd1_data = 32'd0;
            end
            else begin
                rd1_data = regs[{task_sel, rd1_addr}];
            end
            if(rd2_addr == 3'd0) begin
                rd2_data = 32'd0;
            end
            else begin
                rd2_data = regs[{task_sel, rd2_addr}];
            end
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            for(i = 0; i < 32; i = i + 1) begin
                regs[i] <= 32'd0;
            end
        end
        else begin
            if(bank_clear[0]) begin
                for(i = 1; i < 8; i = i + 1) begin
                    regs[i] <= 32'd0;
                end
            end
            if(bank_clear[1]) begin
                for(i = 9; i < 16; i = i + 1) begin
                    regs[i] <= 32'd0;
                end
            end
            if(bank_clear[2]) begin
                for(i = 17; i < 24; i = i + 1) begin
                    regs[i] <= 32'd0;
                end
            end
            if(bank_clear[3]) begin
                for(i = 25; i < 32; i = i + 1) begin
                    regs[i] <= 32'd0;
                end
            end
            if(we) begin
                if(waddr != 3'd0) begin
                    regs[{task_sel, waddr}] <= wdata;
                end
            end
        end
    end
endmodule
