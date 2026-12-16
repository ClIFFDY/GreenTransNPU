`timescale 1ns / 1ps

module npu_mac_postproc(
    input clk, rst,
    input in_valid,
    input [511:0] din,
    input [127:0] bias_vec,
    input [4:0] shift,
    input relu_en,
    input act_en,
    input lut_we,
    input [5:0] lut_waddr,
    input [31:0] lut_wdata,
    input out_ready,
    output reg out_valid,
    output reg [127:0] dout
    );

    localparam IDLE   = 1'd0;
    localparam LUT_RN = 1'd1;

    wire [127:0] q_raw1;
    wire [7:0] q_lut;
    reg state;
    reg [3:0] lane;
    reg [127:0] q_raw2;

    genvar n;
    // 16 lane 并行：+bias -> round/算术右移(requant) -> ReLU -> 饱和到 INT8
    generate
        for(n = 0; n < 16; n = n + 1) begin : g_lane
            npu_pp_lane u_lane (
                .x($signed(din[n*32 +: 32])),
                .b($signed(bias_vec[(n & 3)*32 +: 32])),
                .sh(shift),
                .relu_en(relu_en),
                .q_pp(q_raw1[n*8 +: 8])
            );
        end
    endgenerate

    // 8-bit 激活查表：GELU 等逐元素非线性（act_en 有效时使用）
    npu_pp_act_lut u_act_lut (
        .clk(clk),
        .we(lut_we),
        .waddr(lut_waddr),
        .wdata(lut_wdata),
        .index(q_raw2[lane*8 +: 8]),
        .q_lut(q_lut)
    );

    always @(posedge clk) begin
        if(rst) begin
            out_valid <= 1'd0;
            dout <= 128'd0;
            state <= IDLE;
            lane <= 4'd0;
            q_raw2 <= 128'd0;
        end
        else begin
            if(out_valid && out_ready) begin
                out_valid <= 1'd0;
            end
            if(state == IDLE) begin
                if(in_valid) begin
                    if(act_en) begin
                        q_raw2 <= q_raw1;
                        lane <= 4'd0;
                        state <= LUT_RN;
                    end
                    else begin
                        dout <= q_raw1;
                        out_valid <= 1'd1;
                    end
                end
            end
            else begin
                dout[lane*8 +: 8] <= q_lut;
                if(lane == 4'd15) begin
                    out_valid <= 1'd1;
                    state <= IDLE;
                end
                else begin
                    lane <= lane + 4'd1;
                end
            end
        end
    end
endmodule
