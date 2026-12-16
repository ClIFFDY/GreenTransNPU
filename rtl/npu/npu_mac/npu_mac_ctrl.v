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
    input [15:0] arr_done,
    output reg [5:0] raddr,
    output reg arr_rst,
    output reg [3:0] k_chunks,
    output reg last_block,
    // postproc
    input post_valid,
    input [127:0] post_data,
    output reg [4:0] post_shift,
    output reg post_relu,
    output reg post_act,
    output reg [127:0] bias_vec,
    // A/B FIFO status/control
    input [6:0] a_count,
    input [6:0] b_count,
    input a_full,
    input b_full,
    input a_empty,
    input b_empty,
    output reg fifo_rd_en,
    // result / event
    output reg [127:0] c_reg,
    output reg irq
    );

    localparam IDLE  = 2'd0,
               RUN   = 2'd1,
               WAITP = 2'd2;

    reg [1:0] state;
    reg start_req;

    // CSR write decode + control FSM
    always @(posedge clk) begin
        if(rst) begin
            state <= IDLE;
            start_req <= 1'd0;
            raddr <= 6'd0;
            arr_rst <= 1'd1;
            k_chunks <= 4'd1;
            last_block <= 1'd0;
            post_shift <= 5'd0;
            post_relu <= 1'd0;
            post_act <= 1'd0;
            bias_vec <= 128'd0;
            c_reg <= 128'd0;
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
                else if(csr_waddr == 11'd12) begin
                    bias_vec[31:0] <= csr_wdata;
                end
                else if(csr_waddr == 11'd16) begin
                    bias_vec[63:32] <= csr_wdata;
                end
                else if(csr_waddr == 11'd20) begin
                    bias_vec[95:64] <= csr_wdata;
                end
                else if(csr_waddr == 11'd24) begin
                    bias_vec[127:96] <= csr_wdata;
                end

            end

            if(state == IDLE) begin
                arr_rst <= 1'd1;
                raddr <= 6'd0;
                if(start_req) begin
                    arr_rst <= 1'd0;
                    raddr <= 6'd1;
                    state <= RUN;
                end
            end
            else if(state == RUN) begin
                if(arr_done == 16'hffff) begin
                    arr_rst <= 1'd1;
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
                end
            end
            else begin
                if(post_valid) begin
                    c_reg <= post_data;
                    irq <= 1'd1;
                    state <= IDLE;
                end
            end
        end
    end

    // pop A/B FIFO once per array beat while RUN (stop on last arr_done cycle)
    always @(*) begin
        fifo_rd_en = (state == RUN) && (arr_done != 16'hffff);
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
        else if(csr_raddr == 11'd12) begin
            csr_rdata = bias_vec[31:0];
        end
        else if(csr_raddr == 11'd16) begin
            csr_rdata = bias_vec[63:32];
        end
        else if(csr_raddr == 11'd20) begin
            csr_rdata = bias_vec[95:64];
        end
        else if(csr_raddr == 11'd24) begin
            csr_rdata = bias_vec[127:96];
        end
        else if(csr_raddr >= 11'd768 && csr_raddr <= 11'd780) begin
            csr_rdata = c_reg[((csr_raddr - 11'd768) >> 2)*32 +: 32];
        end
        else if(csr_raddr == 11'd72) begin
            csr_rdata = {14'd0, b_empty, b_full, a_empty, a_full, b_count, a_count};
        end
    end
endmodule
