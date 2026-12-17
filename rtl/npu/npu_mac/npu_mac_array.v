`timescale 1ns / 1ps

(* use_dsp = "yes" *) module npu_mac_array(
    input clk, rst,
    input arr_rst,
    input [3:0] k_chunks,
    input last_block,
    input [63:0] a_8,
    input [127:0] b_16,
    output reg [127:0] done,
    output reg [4095:0] result_8x16
    );

    reg [2:0] cnt;
    reg [3:0] chunk;
    reg issue_done;
    reg issue_en;
    reg v1;
    reg prod_last;
    reg block_done;

    always @(*) begin
        issue_en = !issue_done && !block_done;
    end

    // Two-stage issue/retire control: stage 1 issues one K step per cycle,
    // stage 2 retires one product per cycle; final result is captured one cycle
    // after the last product is issued.
    always @(posedge clk) begin
        if(rst) begin
            cnt <= 3'd0;
            chunk <= 4'd0;
            issue_done <= 1'b0;
            v1 <= 1'b0;
            prod_last <= 1'b0;
            block_done <= 1'b0;
        end
        else if(arr_rst) begin
            cnt <= 3'd0;
            chunk <= 4'd0;
            issue_done <= 1'b0;
            v1 <= 1'b0;
            prod_last <= 1'b0;
            block_done <= 1'b0;
        end
        else begin
            if(v1 && prod_last) begin
                block_done <= 1'b1;
            end

            if(issue_en) begin
                v1 <= 1'b1;
                prod_last <= (cnt == 3'd7) && (chunk == k_chunks - 4'd1);
                if(cnt < 3'd7) begin
                    cnt <= cnt + 3'd1;
                end
                else begin
                    cnt <= 3'd0;
                    if(chunk == k_chunks - 4'd1) begin
                        issue_done <= 1'b1;
                    end
                    else begin
                        chunk <= chunk + 4'd1;
                    end
                end
            end
            else begin
                v1 <= 1'b0;
            end
        end
    end

    genvar i, j;
    generate
        for(i = 0; i < 8; i = i + 1) begin : g_row
            for(j = 0; j < 16; j = j + 1) begin : g_col
                reg signed [15:0] prod;
                reg signed [31:0] acc;

                always @(posedge clk) begin
                    if(rst) begin
                        prod <= 16'sd0;
                        acc <= 32'sd0;
                        done[i*16 + j] <= 1'b0;
                        result_8x16[(i*16 + j)*32 +: 32] <= 32'd0;
                    end
                    else if(arr_rst) begin
                        done[i*16 + j] <= 1'b0;
                    end
                    else begin
                        if(issue_en) begin
                            prod <= $signed(a_8[i*8 +: 8]) * $signed(b_16[j*8 +: 8]);
                        end
                        if(v1) begin
                            if(prod_last) begin
                                done[i*16 + j] <= 1'b1;
                                if(last_block) begin
                                    result_8x16[(i*16 + j)*32 +: 32] <= acc + prod;
                                    acc <= 32'sd0;
                                end
                                else begin
                                    acc <= acc + prod;
                                end
                            end
                            else begin
                                done[i*16 + j] <= 1'b0;
                                acc <= acc + prod;
                            end
                        end
                        else begin
                            done[i*16 + j] <= 1'b0;
                        end
                    end
                end
            end
        end
    endgenerate
endmodule
