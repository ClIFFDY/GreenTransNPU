`timescale 1ns / 1ps

module npu_mac_fifo(
    input clk, rst,
    // push to A FIFO / B FIFO (one 32-bit packed word per beat)
    input a_we,
    input [31:0] a_wdata,
    input b_we,
    input [31:0] b_wdata,
    // pop one A word + one B word for the array (shared rd_en)
    input rd_en,
    output reg [31:0] a_rdata,
    output reg [31:0] b_rdata,
    // status
    output reg [6:0] a_count,
    output reg [6:0] b_count,
    output reg a_full,
    output reg b_full,
    output reg a_empty,
    output reg b_empty
    );

    // 64 x 32-bit each: one full K=64 block
    reg [31:0] a_mem [0:63];
    reg [31:0] b_mem [0:63];
    reg [5:0] a_wptr, a_rptr;
    reg [5:0] b_wptr, b_rptr;

    always @(*) begin
        a_rdata = a_mem[a_rptr];
        b_rdata = b_mem[b_rptr];
        a_full = (a_count == 7'd64);
        b_full = (b_count == 7'd64);
        a_empty = (a_count == 7'd0);
        b_empty = (b_count == 7'd0);
    end

    always @(posedge clk) begin
        if(rst) begin
            a_wptr <= 6'd0;
            a_rptr <= 6'd0;
            b_wptr <= 6'd0;
            b_rptr <= 6'd0;
            a_count <= 7'd0;
            b_count <= 7'd0;
        end
        else begin
            if(a_we && !a_full) begin
                a_mem[a_wptr] <= a_wdata;
                a_wptr <= a_wptr + 6'd1;
            end
            if(rd_en && !a_empty) begin
                a_rptr <= a_rptr + 6'd1;
            end
            case({(a_we && !a_full), (rd_en && !a_empty)})
                2'b10: a_count <= a_count + 7'd1;
                2'b01: a_count <= a_count - 7'd1;
                default: a_count <= a_count;
            endcase

            if(b_we && !b_full) begin
                b_mem[b_wptr] <= b_wdata;
                b_wptr <= b_wptr + 6'd1;
            end
            if(rd_en && !b_empty) begin
                b_rptr <= b_rptr + 6'd1;
            end
            case({(b_we && !b_full), (rd_en && !b_empty)})
                2'b10: b_count <= b_count + 7'd1;
                2'b01: b_count <= b_count - 7'd1;
                default: b_count <= b_count;
            endcase
        end
    end
endmodule
