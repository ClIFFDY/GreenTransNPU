`timescale 1ns / 1ps

module npu_mac_fifo(
    input clk, rst,
    // A row banks: low 4 rows and high 4 rows (64 x 32-bit each)
    input a_lo_we,
    input [31:0] a_lo_wdata,
    input a_hi_we,
    input [31:0] a_hi_wdata,
    // B column banks: 4 groups x 4 columns (64 x 32-bit each)
    input b0_we,
    input [31:0] b0_wdata,
    input b1_we,
    input [31:0] b1_wdata,
    input b2_we,
    input [31:0] b2_wdata,
    input b3_we,
    input [31:0] b3_wdata,
    // pop one K step from all banks
    input rd_en,
    output reg [63:0] a_8,
    output reg [127:0] b_16,
    // status
    output reg [6:0] a_count,
    output reg [6:0] b_count,
    output reg a_full,
    output reg b_full,
    output reg a_empty,
    output reg b_empty
    );

    // 64 x 32-bit per bank: one full K=64 block
    reg [31:0] a_lo_mem [0:63];
    reg [31:0] a_hi_mem [0:63];
    reg [31:0] b0_mem [0:63];
    reg [31:0] b1_mem [0:63];
    reg [31:0] b2_mem [0:63];
    reg [31:0] b3_mem [0:63];

    reg [5:0] a_lo_wptr, a_hi_wptr;
    reg [5:0] b0_wptr, b1_wptr, b2_wptr, b3_wptr;
    reg [5:0] rptr;
    reg [6:0] ac_lo, ac_hi, bc0, bc1, bc2, bc3;

    always @(*) begin
        a_8 = {a_hi_mem[rptr], a_lo_mem[rptr]};
        b_16 = {b3_mem[rptr], b2_mem[rptr], b1_mem[rptr], b0_mem[rptr]};
        a_count = (ac_lo < ac_hi) ? ac_lo : ac_hi;
        b_count = (bc0 < bc1) ? bc0 : bc1;
        if(bc2 < b_count) b_count = bc2;
        if(bc3 < b_count) b_count = bc3;
        a_full = (ac_lo == 7'd64) || (ac_hi == 7'd64);
        b_full = (bc0 == 7'd64) || (bc1 == 7'd64) ||
                 (bc2 == 7'd64) || (bc3 == 7'd64);
        a_empty = (ac_lo == 7'd0) || (ac_hi == 7'd0);
        b_empty = (bc0 == 7'd0) || (bc1 == 7'd0) ||
                  (bc2 == 7'd0) || (bc3 == 7'd0);
    end

    always @(posedge clk) begin
        if(rst) begin
            a_lo_wptr <= 6'd0;
            a_hi_wptr <= 6'd0;
            b0_wptr <= 6'd0;
            b1_wptr <= 6'd0;
            b2_wptr <= 6'd0;
            b3_wptr <= 6'd0;
            rptr <= 6'd0;
            ac_lo <= 7'd0;
            ac_hi <= 7'd0;
            bc0 <= 7'd0;
            bc1 <= 7'd0;
            bc2 <= 7'd0;
            bc3 <= 7'd0;
        end
        else begin
            if(a_lo_we && (ac_lo < 7'd64)) begin
                a_lo_mem[a_lo_wptr] <= a_lo_wdata;
                a_lo_wptr <= a_lo_wptr + 6'd1;
            end
            if(a_hi_we && (ac_hi < 7'd64)) begin
                a_hi_mem[a_hi_wptr] <= a_hi_wdata;
                a_hi_wptr <= a_hi_wptr + 6'd1;
            end
            if(b0_we && (bc0 < 7'd64)) begin
                b0_mem[b0_wptr] <= b0_wdata;
                b0_wptr <= b0_wptr + 6'd1;
            end
            if(b1_we && (bc1 < 7'd64)) begin
                b1_mem[b1_wptr] <= b1_wdata;
                b1_wptr <= b1_wptr + 6'd1;
            end
            if(b2_we && (bc2 < 7'd64)) begin
                b2_mem[b2_wptr] <= b2_wdata;
                b2_wptr <= b2_wptr + 6'd1;
            end
            if(b3_we && (bc3 < 7'd64)) begin
                b3_mem[b3_wptr] <= b3_wdata;
                b3_wptr <= b3_wptr + 6'd1;
            end

            if(rd_en) begin
                rptr <= rptr + 6'd1;
            end

            case({(a_lo_we && (ac_lo < 7'd64)), (rd_en && (ac_lo != 7'd0))})
                2'b10: ac_lo <= ac_lo + 7'd1;
                2'b01: ac_lo <= ac_lo - 7'd1;
                default: ac_lo <= ac_lo;
            endcase
            case({(a_hi_we && (ac_hi < 7'd64)), (rd_en && (ac_hi != 7'd0))})
                2'b10: ac_hi <= ac_hi + 7'd1;
                2'b01: ac_hi <= ac_hi - 7'd1;
                default: ac_hi <= ac_hi;
            endcase
            case({(b0_we && (bc0 < 7'd64)), (rd_en && (bc0 != 7'd0))})
                2'b10: bc0 <= bc0 + 7'd1;
                2'b01: bc0 <= bc0 - 7'd1;
                default: bc0 <= bc0;
            endcase
            case({(b1_we && (bc1 < 7'd64)), (rd_en && (bc1 != 7'd0))})
                2'b10: bc1 <= bc1 + 7'd1;
                2'b01: bc1 <= bc1 - 7'd1;
                default: bc1 <= bc1;
            endcase
            case({(b2_we && (bc2 < 7'd64)), (rd_en && (bc2 != 7'd0))})
                2'b10: bc2 <= bc2 + 7'd1;
                2'b01: bc2 <= bc2 - 7'd1;
                default: bc2 <= bc2;
            endcase
            case({(b3_we && (bc3 < 7'd64)), (rd_en && (bc3 != 7'd0))})
                2'b10: bc3 <= bc3 + 7'd1;
                2'b01: bc3 <= bc3 - 7'd1;
                default: bc3 <= bc3;
            endcase
        end
    end
endmodule
