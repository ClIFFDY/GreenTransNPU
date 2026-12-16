`timescale 1ns / 1ps

module npu_top(
    input clk, rst,
    // ==================== AXI4-Lite slave ====================
    input [31:0] awaddr,
    input [2:0] awprot,
    input awvalid,
    input [31:0] wdata,
    input [3:0] wstrb,
    input wvalid,
    input bready,
    input [31:0] araddr,
    input [2:0] arprot,
    input arvalid,
    input rready,
    output awready,
    output wready,
    output [1:0] bresp,
    output bvalid,
    output arready,
    output [31:0] rdata,
    output [1:0] rresp,
    output rvalid
    );

    wire m_req_valid;
    wire m_req_ready;
    wire m_we;
    wire [11:0] m_addr;
    wire [15:0] m_wstrb;
    wire [127:0] m_wdata;
    wire m_rvalid;
    wire m_rready;
    wire [127:0] m_rdata;
    wire [127:0] c_reg;
    wire mac_irq;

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
        .m_req_valid(m_req_valid),
        .m_req_ready(m_req_ready),
        .m_we(m_we),
        .m_addr(m_addr),
        .m_wstrb(m_wstrb),
        .m_wdata(m_wdata),
        .m_rvalid(m_rvalid),
        .m_rready(m_rready),
        .m_rdata(m_rdata)
        );

    npu_mac_top u_mac(
        .clk(clk),
        .rst(rst),
        .bus_req_valid(m_req_valid),
        .bus_req_ready(m_req_ready),
        .bus_we(m_we),
        .bus_addr(m_addr),
        .bus_wstrb(m_wstrb),
        .bus_wdata(m_wdata),
        .bus_rvalid(m_rvalid),
        .bus_rready(m_rready),
        .bus_rdata(m_rdata),
        .c_reg(c_reg),
        .irq(mac_irq)
        );
endmodule
