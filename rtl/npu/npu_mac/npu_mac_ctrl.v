`timescale 1ns / 1ps

module npu_mac_ctrl(
    input clk, rst,
    // CSR slave (local byte offsets, 11-bit)
    input csr_we,
    input [10:0] csr_waddr,
    input [31:0] csr_wdata,
    input [10:0] csr_raddr,
    output reg [31:0] csr_rdata,
    // MAC array
    input [127:0] arr_done,
    output reg [5:0] raddr,
    output reg arr_rst,
    output reg [3:0] k_chunks,
    output reg last_block,
    // postproc
    input post_valid,
    input post_pull_done,
    input [1023:0] post_data,
    output reg [4:0] post_shift,
    output reg post_relu,
    output reg post_act,
    output reg [511:0] bias_vec,
    // A/B FIFO status/control
    input [6:0] a_count,
    input [6:0] b_count,
    input a_full,
    input b_full,
    input a_empty,
    input b_empty,
    output reg fifo_rd_en,
    // result / event
    output reg [1023:0] c_reg,
    output reg irq
    );

    localparam IDLE  = 2'd0,
               RUN   = 2'd1,
               WAITP = 2'd2;

    reg [1:0] state;
    reg start_req;
    reg [6:0] issue_cnt;
    integer c_sel;
    integer b_sel_w;
    integer b_sel_r;

    // CSR write decode + control FSM
    always @(posedge clk) begin
        if(rst) begin
            state <= IDLE;
            start_req <= 1'd0;
            issue_cnt <= 7'd0;
            raddr <= 6'd0;
            arr_rst <= 1'd1;
            k_chunks <= 4'd1;
            last_block <= 1'd0;
            post_shift <= 5'd0;
            post_relu <= 1'd0;
            post_act <= 1'd0;
            bias_vec <= 512'd0;
            c_reg <= 1024'd0;
            irq <= 1'd0;
        end
        else begin
            start_req <= 1'd0;

            if(csr_we) begin
                if(csr_waddr == 11'd0) begin
                    k_chunks <= csr_wdata[4:1];
                    last_block <= csr_wdata[5];
                    if(csr_wdata[0]) begin
                        start_req <= 1'd1;
                        irq <= 1'd0;
                    end
                end
                else if(csr_waddr == 11'd4) begin
                    if(csr_wdata[0]) begin
                        irq <= 1'd0;
                    end
                end
                else if(csr_waddr == 11'd8) begin
                    post_shift <= csr_wdata[4:0];
                    post_relu <= csr_wdata[5];
                    post_act <= csr_wdata[6];
                end

                for(b_sel_w = 0; b_sel_w < 16; b_sel_w = b_sel_w + 1) begin
                    if(csr_waddr == ((b_sel_w < 4) ? (11'd12 + b_sel_w*4) : (11'd60 + b_sel_w*4))) begin
                        bias_vec[b_sel_w*32 +: 32] <= csr_wdata;
                    end
                end
            end

            if(state == IDLE) begin
                arr_rst <= 1'd1;
                issue_cnt <= 7'd0;
                raddr <= 6'd0;
                if(start_req) begin
                    arr_rst <= 1'd0;
                    raddr <= 6'd1;
                    state <= RUN;
                end
            end
            else if(state == RUN) begin
                if(arr_done == {128{1'b1}}) begin
                    arr_rst <= 1'd1;
                    issue_cnt <= 7'd0;
                    raddr <= 6'd0;
                    if(last_block) begin
                        state <= WAITP;
                    end
                    else begin
                        irq <= 1'd1;
                        state <= IDLE;
                    end
                end
                else begin
                    raddr <= raddr + 6'd1;
                    if(issue_cnt < {k_chunks, 3'b000}) begin
                        issue_cnt <= issue_cnt + 7'd1;
                    end
                end
            end
            else begin
                if(post_pull_done) begin
                    state <= IDLE;
                end
            end

            if(post_valid) begin
                c_reg <= post_data;
                irq <= 1'd1;
            end
        end
    end

    // pop A/B FIFO once per array beat while RUN (exact k_chunks*8 beats)
    always @(*) begin
        fifo_rd_en = (state == RUN) && (issue_cnt < {k_chunks, 3'b000}) && (arr_done != {128{1'b1}});
    end

    // CSR read mux
    always @(*) begin
        csr_rdata = 32'd0;
        if(csr_raddr == 11'd4) begin
            csr_rdata = {30'd0, (state != IDLE), irq};
        end
        else if(csr_raddr == 11'd8) begin
            csr_rdata = {25'd0, post_act, post_relu, post_shift};
        end
        else if(csr_raddr >= 11'd768 && csr_raddr <= 11'd892) begin
            for(c_sel = 0; c_sel < 32; c_sel = c_sel + 1) begin
                if(csr_raddr[6:2] == c_sel) begin
                    csr_rdata = c_reg[c_sel*32 +: 32];
                end
            end
        end
        else if(csr_raddr == 11'd72) begin
            csr_rdata = {14'd0, b_empty, b_full, a_empty, a_full, b_count, a_count};
        end

        for(b_sel_r = 0; b_sel_r < 16; b_sel_r = b_sel_r + 1) begin
            if(csr_raddr == ((b_sel_r < 4) ? (11'd12 + b_sel_r*4) : (11'd60 + b_sel_r*4))) begin
                csr_rdata = bias_vec[b_sel_r*32 +: 32];
            end
        end
    end
endmodule
