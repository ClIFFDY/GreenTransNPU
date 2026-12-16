`timescale 1ns / 1ps

module npu_sched_csr(
    input clk, rst,
    // ==================== register access from schedunit top ====================
    input csr_we,
    input [7:0] csr_addr,
    input [3:0] csr_wstrb,
    input [31:0] csr_wdata,
    output reg [31:0] csr_rdata,
    // ==================== status from scheduler ====================
    input busy,
    input done_set,
    input if_full,
    input if_empty,
    // ==================== control out ====================
    output reg flush,
    output reg [15:0] pack_stride
    );

    reg done_sticky;

    always @(*) begin
        if(csr_addr == 8'd4) begin
            csr_rdata = {28'd0, if_empty, if_full, busy, done_sticky};
        end
        else if(csr_addr == 8'd8) begin
            csr_rdata = {16'd0, pack_stride};
        end
        else begin
            csr_rdata = 32'd0;
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            done_sticky <= 1'b0;
            flush <= 1'b0;
            pack_stride <= 16'd0;
        end
        else begin
            flush <= 1'b0;

            if(csr_we) begin
                if(csr_addr == 8'd0) begin
                    if(csr_wstrb[0] && csr_wdata[0]) begin
                        flush <= 1'b1;
                    end
                    if(csr_wstrb[0] && csr_wdata[1]) begin
                        done_sticky <= 1'b0;
                    end
                end
                else if(csr_addr == 8'd8) begin
                    if(csr_wstrb[0]) begin
                        pack_stride[7:0] <= csr_wdata[7:0];
                    end
                    if(csr_wstrb[1]) begin
                        pack_stride[15:8] <= csr_wdata[15:8];
                    end
                end
            end

            if(done_set) begin
                done_sticky <= 1'b1;
            end
        end
    end
endmodule
