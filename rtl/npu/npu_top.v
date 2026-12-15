`timescale 1ns / 1ps

module npu_top(
    input clk, rst,
    // ==================== AXI4-Lite slave ====================
    input [31:0] awaddr,
    input [2:0] awprot,
    input awvalid,
    output awready,
    input [31:0] wdata,
    input [3:0] wstrb,
    input wvalid,
    output wready,
    output [1:0] bresp,
    output bvalid,
    input bready,
    input [31:0] araddr,
    input [2:0] arprot,
    input arvalid,
    output arready,
    output [31:0] rdata,
    output [1:0] rresp,
    output rvalid,
    input rready
    );

    wire start;
    wire [3:0] k_chunks;
    wire done_clr;
    wire [5:0] waddr_a;
    wire [31:0] wdata_a;
    wire we_a;
    wire [5:0] waddr_b;
    wire [31:0] wdata_b;
    wire we_b;
    wire [31:0] status;
    wire [511:0] c_reg;
    wire ctrl_done;

    wire [31:0] a_4;
    wire [31:0] b_4;
    wire [5:0] raddr;
    wire arr_rst;
    wire [15:0] arr_done;
    wire [511:0] arr_result;

    axi_bus_port u_port(
        .clk(clk),
        .rst(rst),
        .awaddr(awaddr),
        .awprot(awprot),
        .awvalid(awvalid),
        .awready(awready),
        .wdata(wdata),
        .wstrb(wstrb),
        .wvalid(wvalid),
        .wready(wready),
        .bresp(bresp),
        .bvalid(bvalid),
        .bready(bready),
        .araddr(araddr),
        .arprot(arprot),
        .arvalid(arvalid),
        .arready(arready),
        .rdata(rdata),
        .rresp(rresp),
        .rvalid(rvalid),
        .rready(rready),
        .start(start),
        .k_chunks(k_chunks),
        .done_clr(done_clr),
        .we_a(we_a),
        .waddr_a(waddr_a),
        .wdata_a(wdata_a),
        .we_b(we_b),
        .waddr_b(waddr_b),
        .wdata_b(wdata_b),
        .status(status),
        .c_reg(c_reg)
        );

    npu_csr u_csr(
        .clk(clk),
        .rst(rst),
        .npu_done(ctrl_done),
        .done_clr(done_clr),
        .status(status)
        );

    npu_buffer_ab u_buf_a(
        .clk(clk),
        .rst(rst),
        .we(we_a),
        .waddr(waddr_a),
        .wdata(wdata_a),
        .raddr(raddr),
        .rdata(a_4)
        );

    npu_buffer_ab u_buf_b(
        .clk(clk),
        .rst(rst),
        .we(we_b),
        .waddr(waddr_b),
        .wdata(wdata_b),
        .raddr(raddr),
        .rdata(b_4)
        );

    mac_array u_mac(
        .clk(clk),
        .rst(arr_rst),
        .k_chunks(k_chunks),
        .a_4(a_4),
        .b_4(b_4),
        .done(arr_done),
        .result_4(arr_result)
        );

    npu_ctrl u_ctrl(
        .clk(clk),
        .rst(rst),
        .start(start),
        .arr_done(arr_done),
        .result_4(arr_result),
        .raddr(raddr),
        .arr_rst(arr_rst),
        .c_reg(c_reg),
        .done(ctrl_done)
        );

endmodule
