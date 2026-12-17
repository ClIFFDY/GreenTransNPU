`timescale 1ns / 1ps

module npu_mac_postproc(
    input clk, rst,
    input in_valid,
    input [4095:0] din,
    input [511:0] bias_vec,
    input [4:0] shift,
    input relu_en,
    input act_en,
    input lut_we,
    input [5:0] lut_waddr,
    input [31:0] lut_wdata,
    input out_ready,
    output reg pull_done,
    output reg out_valid,
    output reg [1023:0] dout
    );

    localparam IDLE = 1'd0;
    localparam RUN  = 1'd1;

    wire [127:0] q_word_w;
    wire [127:0] q_lut_w;
    reg [511:0] pull_word;
    reg [127:0] bias_grp;
    reg [127:0] q_pipe;
    reg [127:0] chunk_w;
    reg [2:0] sb;
    reg que_vld;
    reg que_last;
    reg state;

    // Select 16 accumulators of one 4x4 subblock from the 8x16 result.
    always @(*) begin
        case(sb)
            3'd0: pull_word = {din[1632 +: 32], din[1600 +: 32], din[1568 +: 32], din[1536 +: 32], din[1120 +: 32], din[1088 +: 32], din[1056 +: 32], din[1024 +: 32], din[608 +: 32], din[576 +: 32], din[544 +: 32], din[512 +: 32], din[96 +: 32], din[64 +: 32], din[32 +: 32], din[0 +: 32]};
            3'd1: pull_word = {din[1760 +: 32], din[1728 +: 32], din[1696 +: 32], din[1664 +: 32], din[1248 +: 32], din[1216 +: 32], din[1184 +: 32], din[1152 +: 32], din[736 +: 32], din[704 +: 32], din[672 +: 32], din[640 +: 32], din[224 +: 32], din[192 +: 32], din[160 +: 32], din[128 +: 32]};
            3'd2: pull_word = {din[1888 +: 32], din[1856 +: 32], din[1824 +: 32], din[1792 +: 32], din[1376 +: 32], din[1344 +: 32], din[1312 +: 32], din[1280 +: 32], din[864 +: 32], din[832 +: 32], din[800 +: 32], din[768 +: 32], din[352 +: 32], din[320 +: 32], din[288 +: 32], din[256 +: 32]};
            3'd3: pull_word = {din[2016 +: 32], din[1984 +: 32], din[1952 +: 32], din[1920 +: 32], din[1504 +: 32], din[1472 +: 32], din[1440 +: 32], din[1408 +: 32], din[992 +: 32], din[960 +: 32], din[928 +: 32], din[896 +: 32], din[480 +: 32], din[448 +: 32], din[416 +: 32], din[384 +: 32]};
            3'd4: pull_word = {din[3680 +: 32], din[3648 +: 32], din[3616 +: 32], din[3584 +: 32], din[3168 +: 32], din[3136 +: 32], din[3104 +: 32], din[3072 +: 32], din[2656 +: 32], din[2624 +: 32], din[2592 +: 32], din[2560 +: 32], din[2144 +: 32], din[2112 +: 32], din[2080 +: 32], din[2048 +: 32]};
            3'd5: pull_word = {din[3808 +: 32], din[3776 +: 32], din[3744 +: 32], din[3712 +: 32], din[3296 +: 32], din[3264 +: 32], din[3232 +: 32], din[3200 +: 32], din[2784 +: 32], din[2752 +: 32], din[2720 +: 32], din[2688 +: 32], din[2272 +: 32], din[2240 +: 32], din[2208 +: 32], din[2176 +: 32]};
            3'd6: pull_word = {din[3936 +: 32], din[3904 +: 32], din[3872 +: 32], din[3840 +: 32], din[3424 +: 32], din[3392 +: 32], din[3360 +: 32], din[3328 +: 32], din[2912 +: 32], din[2880 +: 32], din[2848 +: 32], din[2816 +: 32], din[2400 +: 32], din[2368 +: 32], din[2336 +: 32], din[2304 +: 32]};
            3'd7: pull_word = {din[4064 +: 32], din[4032 +: 32], din[4000 +: 32], din[3968 +: 32], din[3552 +: 32], din[3520 +: 32], din[3488 +: 32], din[3456 +: 32], din[3040 +: 32], din[3008 +: 32], din[2976 +: 32], din[2944 +: 32], din[2528 +: 32], din[2496 +: 32], din[2464 +: 32], din[2432 +: 32]};
            default: pull_word = 512'd0;
        endcase
    end

    always @(*) begin
        case(sb[1:0])
            2'd0: bias_grp = bias_vec[127:0];
            2'd1: bias_grp = bias_vec[255:128];
            2'd2: bias_grp = bias_vec[383:256];
            2'd3: bias_grp = bias_vec[511:384];
            default: bias_grp = 128'd0;
        endcase
    end

    genvar ri, cj;
    generate
        for(ri = 0; ri < 4; ri = ri + 1) begin : g_ri
            for(cj = 0; cj < 4; cj = cj + 1) begin : g_cj
                npu_pp_lane u_lane (
                    .x($signed(pull_word[(ri*4 + cj)*32 +: 32])),
                    .b($signed(bias_grp[cj*32 +: 32])),
                    .sh(shift),
                    .relu_en(relu_en),
                    .q_pp(q_word_w[(ri*4 + cj)*8 +: 8])
                    );
                npu_pp_act_lut u_lut (
                    .clk(clk),
                    .we(lut_we),
                    .waddr(lut_waddr),
                    .wdata(lut_wdata),
                    .index(q_pipe[(ri*4 + cj)*8 +: 8]),
                    .q_lut(q_lut_w[(ri*4 + cj)*8 +: 8])
                    );
            end
        end
    endgenerate

    always @(*) begin
        if(act_en) begin
            chunk_w = q_lut_w;
        end
        else begin
            chunk_w = q_pipe;
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            state <= IDLE;
            sb <= 3'd0;
            q_pipe <= 128'd0;
            que_vld <= 1'b0;
            que_last <= 1'b0;
            pull_done <= 1'b0;
            out_valid <= 1'b0;
            dout <= 1024'd0;
        end
        else begin
            pull_done <= 1'b0;
            if(out_valid && out_ready) begin
                out_valid <= 1'b0;
            end

            if(que_vld) begin
                dout <= {chunk_w, dout[1023:128]};
                if(que_last) begin
                    out_valid <= 1'b1;
                end
            end

            if(state == IDLE) begin
                sb <= 3'd0;
                que_vld <= 1'b0;
                que_last <= 1'b0;
                if(in_valid) begin
                    q_pipe <= q_word_w;
                    que_vld <= 1'b1;
                    que_last <= 1'b0;
                    sb <= 3'd1;
                    state <= RUN;
                end
            end
            else begin
                q_pipe <= q_word_w;
                que_vld <= 1'b1;
                que_last <= (sb == 3'd7);
                if(sb == 3'd7) begin
                    pull_done <= 1'b1;
                    sb <= 3'd0;
                    state <= IDLE;
                end
                else begin
                    sb <= sb + 3'd1;
                end
            end
        end
    end
endmodule
