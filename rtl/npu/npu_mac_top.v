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
    output [127:0] c_reg,
    output irq
    );

    wire [15:0] arr_done;
    wire [511:0] arr_result;
    wire arr_rst;
    wire [3:0] k_chunks;
    wire last_block;
    wire [4:0] post_shift;
    wire post_relu;
    wire post_act;
    wire [127:0] bias_vec;
    wire post_valid;
    wire [127:0] post_data;
    wire fifo_rd_en;
    wire [31:0] a_4;
    wire [31:0] b_4;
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
    reg a_we;
    reg [31:0] a_wdata;
    reg b_we;
    reg [31:0] b_wdata;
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
        a_we = 1'b0;
        a_wdata = bus_wdata[31:0];
        b_we = 1'b0;
        b_wdata = bus_wdata[31:0];
        lut_we = 1'b0;
        lut_waddr = (bus_addr - 12'd1024) >> 2;
        lut_wdata = bus_wdata[31:0];
        if(bus_req_valid && bus_req_ready && bus_we) begin
            if(bus_addr == 12'd64) begin
                a_we = 1'b1;
            end
            else if(bus_addr == 12'd68) begin
                b_we = 1'b1;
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
        .a_4(a_4),
        .b_4(b_4),
        .done(arr_done),
        .result_4(arr_result)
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
        .a_we(a_we),
        .a_wdata(a_wdata),
        .b_we(b_we),
        .b_wdata(b_wdata),
        .rd_en(fifo_rd_en),
        .a_rdata(a_4),
        .b_rdata(b_4),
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
        .out_valid(post_valid),
        .dout(post_data),
        .out_ready(1'd1)
        );
endmodule
