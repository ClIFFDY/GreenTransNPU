`timescale 1ns / 1ps

module npu_sched_regfile(
    input clk, rst,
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

    reg [31:0] regs [0:7];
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
                rd0_data = regs[rd0_addr];
            end
            if(rd1_addr == 3'd0) begin
                rd1_data = 32'd0;
            end
            else begin
                rd1_data = regs[rd1_addr];
            end
            if(rd2_addr == 3'd0) begin
                rd2_data = 32'd0;
            end
            else begin
                rd2_data = regs[rd2_addr];
            end
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            for(i = 0; i < 8; i = i + 1) begin
                regs[i] <= 32'd0;
            end
        end
        else if(we) begin
            if(waddr != 3'd0) begin
                regs[waddr] <= wdata;
            end
        end
    end
endmodule
