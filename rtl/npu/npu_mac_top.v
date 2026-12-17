`timescale 1ns / 1ps

module npu_mac_top(
    input clk, rst,
    // npu_ubus slave port (128b, 12-bit local window)
    input bus_req_valid,
    input bus_rready,
    input bus_we,
    input [11:0] bus_addr,
    input [15:0] bus_wstrb,
    input [127:0] bus_wdata,
    output reg bus_rvalid,
    output reg bus_req_ready,
    output reg [127:0] bus_rdata,
    // result / event
    output [1023:0] c_reg,
    output irq
    );

    wire [127:0] arr_done;
    wire [4095:0] arr_result;
    wire arr_rst;
    wire [3:0] k_chunks;
    wire last_block;
    wire [4:0] post_shift;
    wire post_relu;
    wire post_act;
    wire [511:0] bias_vec;
    wire post_valid;
    wire post_pull_done;
    wire [1023:0] post_data;
    wire fifo_rd_en;
    wire [63:0] a_8;
    wire [127:0] b_16;
    wire [6:0] a_count;
    wire [6:0] b_count;
    wire a_full;
    wire b_full;
    wire a_empty;
    wire b_empty;
    wire [5:0] raddr_unused;

    // local bus decode / target arbitration
    reg csr_we;
    reg [10:0] csr_waddr;
    reg [31:0] csr_wdata;
    reg [10:0] csr_raddr;
    wire [31:0] csr_rdata;
    reg a_lo_we;
    reg a_hi_we;
    reg b0_we;
    reg b1_we;
    reg b2_we;
    reg b3_we;
    reg lut_we;
    reg [5:0] lut_waddr;
    reg [31:0] lut_wdata;

    always @(*) begin
        bus_req_ready = 1'b0;
        if(!rst) begin
            bus_req_ready = (!bus_rvalid) || bus_rready;
        end
    end

    always @(*) begin
        csr_we = 1'b0;
        csr_waddr = bus_addr[10:0];
        csr_wdata = bus_wdata[31:0];
        csr_raddr = bus_addr[10:0];
        a_lo_we = 1'b0;
        a_hi_we = 1'b0;
        b0_we = 1'b0;
        b1_we = 1'b0;
        b2_we = 1'b0;
        b3_we = 1'b0;
        lut_we = 1'b0;
        lut_waddr = (bus_addr - 12'd1024) >> 2;
        lut_wdata = bus_wdata[31:0];
        if(bus_req_valid && bus_req_ready && bus_we) begin
            if(bus_addr == 12'd64) begin
                a_lo_we = 1'b1;
            end
            else if(bus_addr == 12'd68) begin
                b0_we = 1'b1;
            end
            else if(bus_addr == 12'd128) begin
                a_hi_we = 1'b1;
            end
            else if(bus_addr == 12'd132) begin
                b1_we = 1'b1;
            end
            else if(bus_addr == 12'd136) begin
                b2_we = 1'b1;
            end
            else if(bus_addr == 12'd140) begin
                b3_we = 1'b1;
            end
            else if(bus_addr >= 12'd1024 && bus_addr <= 12'd1276) begin
                lut_we = 1'b1;
            end
            else begin
                csr_we = 1'b1;
            end
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            bus_rvalid <= 1'b0;
            bus_rdata <= 128'd0;
        end
        else begin
            if(bus_rvalid && bus_rready) begin
                bus_rvalid <= 1'b0;
            end
            if(bus_req_valid && bus_req_ready && !bus_we) begin
                bus_rdata <= {96'd0, csr_rdata};
                bus_rvalid <= 1'b1;
            end
        end
    end

    npu_mac_array u_array(
        .clk(clk),
        .rst(rst),
        .arr_rst(arr_rst),
        .k_chunks(k_chunks),
        .last_block(last_block),
        .a_8(a_8),
        .b_16(b_16),
        .done(arr_done),
        .result_8x16(arr_result)
        );

    npu_mac_ctrl u_ctrl(
        .clk(clk),
        .rst(rst),
        .csr_we(csr_we),
        .csr_waddr(csr_waddr),
        .csr_wdata(csr_wdata),
        .csr_raddr(csr_raddr),
        .csr_rdata(csr_rdata),
        .arr_done(arr_done),
        .raddr(raddr_unused),
        .arr_rst(arr_rst),
        .k_chunks(k_chunks),
        .last_block(last_block),
        .post_valid(post_valid),
        .post_pull_done(post_pull_done),
        .post_data(post_data),
        .post_shift(post_shift),
        .post_relu(post_relu),
        .post_act(post_act),
        .bias_vec(bias_vec),
        .a_count(a_count),
        .b_count(b_count),
        .a_full(a_full),
        .b_full(b_full),
        .a_empty(a_empty),
        .b_empty(b_empty),
        .fifo_rd_en(fifo_rd_en),
        .c_reg(c_reg),
        .irq(irq)
        );

    npu_mac_fifo u_fifo(
        .clk(clk),
        .rst(rst),
        .a_lo_we(a_lo_we),
        .a_lo_wdata(bus_wdata[31:0]),
        .a_hi_we(a_hi_we),
        .a_hi_wdata(bus_wdata[31:0]),
        .b0_we(b0_we),
        .b0_wdata(bus_wdata[31:0]),
        .b1_we(b1_we),
        .b1_wdata(bus_wdata[31:0]),
        .b2_we(b2_we),
        .b2_wdata(bus_wdata[31:0]),
        .b3_we(b3_we),
        .b3_wdata(bus_wdata[31:0]),
        .rd_en(fifo_rd_en),
        .a_8(a_8),
        .b_16(b_16),
        .a_count(a_count),
        .b_count(b_count),
        .a_full(a_full),
        .b_full(b_full),
        .a_empty(a_empty),
        .b_empty(b_empty)
        );

    npu_mac_postproc u_post(
        .clk(clk),
        .rst(rst),
        .in_valid(arr_done[0] & last_block),
        .din(arr_result),
        .bias_vec(bias_vec),
        .shift(post_shift),
        .relu_en(post_relu),
        .act_en(post_act),
        .lut_we(lut_we),
        .lut_waddr(lut_waddr),
        .lut_wdata(lut_wdata),
        .pull_done(post_pull_done),
        .out_valid(post_valid),
        .dout(post_data),
        .out_ready(1'd1)
        );
endmodule
