`timescale 1ns / 1ps

module npu_mac_array(
    input clk, rst,
    input arr_rst,
    input [3:0] k_chunks,
    input last_block,
    input [31:0] a_4,
    input [31:0] b_4,
    output reg [15:0] done,
    output reg [511:0] result_4
    );

    reg [2:0] cnt;
    reg [3:0] chunk;
    reg block_done;

    // 8 拍一个 k-chunk；chunk 在 k_chunks 个 chunk 后回到 0；
    // 一个 K block 结束时 block_done 置 1 并保持，直到 arr_rst
    always @(posedge clk) begin
        if(rst) begin
            cnt <= 3'd0;
            chunk <= 4'd0;
            block_done <= 1'd0;
        end
        else if(arr_rst) begin
            cnt <= 3'd0;
            chunk <= 4'd0;
            block_done <= 1'd0;
        end
        else if(block_done) begin
            cnt <= 3'd0;
            chunk <= 4'd0;
        end
        else if(cnt < 3'd7) begin
            cnt <= cnt + 3'd1;
        end
        else begin
            cnt <= 3'd0;
            if(chunk == k_chunks - 4'd1) begin
                chunk <= 4'd0;
                block_done <= 1'd1;
            end
            else begin
                chunk <= chunk + 4'd1;
            end
        end
    end

    genvar i, j;
    generate
        for(i = 0; i < 4; i = i + 1) begin : g_row
            for(j = 0; j < 4; j = j + 1) begin : g_col
                reg signed [31:0] acc;

                always @(posedge clk) begin
                    if(rst) begin
                        acc <= 32'd0;
                        done[i*4 + j] <= 1'd0;
                        result_4[(i*4 + j)*32 +: 32] <= 32'd0;
                    end
                    else if(arr_rst) begin
                        done[i*4 + j] <= 1'd0;
                    end
                    else if(block_done) begin
                        done[i*4 + j] <= 1'd0;
                    end
                    else if(cnt < 3'd7) begin
                        done[i*4 + j] <= 1'd0;
                        acc <= acc + $signed(a_4[i*8 +: 8]) * $signed(b_4[j*8 +: 8]);
                    end
                    else if(chunk == k_chunks - 4'd1) begin
                        done[i*4 + j] <= 1'd1;
                        if(last_block) begin
                            result_4[(i*4 + j)*32 +: 32] <= acc + $signed(a_4[i*8 +: 8]) * $signed(b_4[j*8 +: 8]);
                            acc <= 32'd0;
                        end
                        else begin
                            acc <= acc + $signed(a_4[i*8 +: 8]) * $signed(b_4[j*8 +: 8]);
                        end
                    end
                    else begin
                        done[i*4 + j] <= 1'd0;
                        acc <= acc + $signed(a_4[i*8 +: 8]) * $signed(b_4[j*8 +: 8]);
                    end
                end
            end
        end
    endgenerate
endmodule
