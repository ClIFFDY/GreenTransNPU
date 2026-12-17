`timescale 1ns / 1ps

module npu_top(
    input clk, rst,
    // ==================== AXI3 full slave (PS GP, 32-bit, 12-bit ID) ====================
    input [11:0] awid,
    input [31:0] awaddr,
    input [3:0] awlen,
    input [2:0] awsize,
    input [1:0] awburst,
    input [1:0] awlock,
    input [3:0] awcache,
    input [2:0] awprot,
    input awvalid,
    input [11:0] wid,
    input [31:0] wdata,
    input [3:0] wstrb,
    input wlast,
    input wvalid,
    input bready,
    input [11:0] arid,
    input [31:0] araddr,
    input [3:0] arlen,
    input [2:0] arsize,
    input [1:0] arburst,
    input [1:0] arlock,
    input [3:0] arcache,
    input [2:0] arprot,
    input arvalid,
    input rready,
    output awready,
    output wready,
    output [11:0] bid,
    output [1:0] bresp,
    output bvalid,
    output arready,
    output [11:0] rid,
    output [31:0] rdata,
    output [1:0] rresp,
    output rlast,
    output rvalid
    );

    // ==================== AXI bridge -> group 0: mailbox ====================
    wire mb_req_valid;
    wire mb_we;
    wire [11:0] mb_addr;
    wire [3:0] mb_wstrb;
    wire [31:0] mb_wdata;
    wire mb_rready;
    wire mb_req_ready;
    wire mb_rvalid;
    wire [31:0] mb_rdata;
    // ==================== AXI bridge -> group 1: schedunit ====================
    wire sched_req_valid;
    wire sched_we;
    wire [11:0] sched_addr;
    wire [3:0] sched_wstrb;
    wire [31:0] sched_wdata;
    wire sched_rready;
    wire sched_req_ready;
    wire sched_rvalid;
    wire [31:0] sched_rdata;
    // ==================== schedunit -> fabric master ====================
    wire fab_req_valid;
    wire fab_req_ready;
    wire fab_we;
    wire [19:0] fab_addr;
    wire [15:0] fab_wstrb;
    wire [127:0] fab_wdata;
    wire fab_rvalid;
    wire fab_rready;
    wire [127:0] fab_rdata;
    // ==================== fabric slave 0: UB ====================
    wire ub_req_valid;
    wire ub_req_ready;
    wire ub_we;
    wire [18:0] ub_addr;
    wire [15:0] ub_wstrb;
    wire [127:0] ub_wdata;
    wire ub_rvalid;
    wire ub_rready;
    wire [127:0] ub_rdata;
    // ==================== fabric slave 1: MAC ====================
    wire mac_req_valid;
    wire mac_req_ready;
    wire mac_we;
    wire [11:0] mac_addr;
    wire [15:0] mac_wstrb;
    wire [127:0] mac_wdata;
    wire mac_rvalid;
    wire mac_rready;
    wire [127:0] mac_rdata;
    wire [127:0] mac_c_reg;
    wire mac_irq;
    // ==================== fabric slave 2: VEC ====================
    wire vec_req_valid;
    wire vec_req_ready;
    wire vec_we;
    wire [11:0] vec_addr;
    wire [15:0] vec_wstrb;
    wire [127:0] vec_wdata;
    wire vec_rvalid;
    wire vec_rready;
    wire [127:0] vec_rdata;
    wire vec_irq;
    // ==================== fabric slave 3: mailbox ====================
    wire mbx_req_valid;
    wire mbx_req_ready;
    wire mbx_we;
    wire [11:0] mbx_addr;
    wire [15:0] mbx_wstrb;
    wire [127:0] mbx_wdata;
    wire mbx_rvalid;
    wire mbx_rready;
    wire [127:0] mbx_rdata;

    axi_bus_port u_port(
        .clk(clk),
        .rst(rst),
        .awid(awid),
        .awaddr(awaddr),
        .awlen(awlen),
        .awsize(awsize),
        .awburst(awburst),
        .awlock(awlock),
        .awcache(awcache),
        .awprot(awprot),
        .awvalid(awvalid),
        .awready(awready),
        .wid(wid),
        .wdata(wdata),
        .wstrb(wstrb),
        .wlast(wlast),
        .wvalid(wvalid),
        .wready(wready),
        .bid(bid),
        .bresp(bresp),
        .bvalid(bvalid),
        .bready(bready),
        .arid(arid),
        .araddr(araddr),
        .arlen(arlen),
        .arsize(arsize),
        .arburst(arburst),
        .arlock(arlock),
        .arcache(arcache),
        .arprot(arprot),
        .arvalid(arvalid),
        .arready(arready),
        .rid(rid),
        .rdata(rdata),
        .rresp(rresp),
        .rlast(rlast),
        .rvalid(rvalid),
        .rready(rready),
        .mb_req_ready(mb_req_ready),
        .mb_rvalid(mb_rvalid),
        .mb_rdata(mb_rdata),
        .mb_req_valid(mb_req_valid),
        .mb_we(mb_we),
        .mb_addr(mb_addr),
        .mb_wstrb(mb_wstrb),
        .mb_wdata(mb_wdata),
        .mb_rready(mb_rready),
        .sched_req_ready(sched_req_ready),
        .sched_rvalid(sched_rvalid),
        .sched_rdata(sched_rdata),
        .sched_req_valid(sched_req_valid),
        .sched_we(sched_we),
        .sched_addr(sched_addr),
        .sched_wstrb(sched_wstrb),
        .sched_wdata(sched_wdata),
        .sched_rready(sched_rready)
        );

    npu_host_mailbox u_mailbox(
        .clk(clk),
        .rst(rst),
        .host_req_valid(mb_req_valid),
        .host_we(mb_we),
        .host_addr(mb_addr),
        .host_wstrb(mb_wstrb),
        .host_wdata(mb_wdata),
        .host_rready(mb_rready),
        .host_req_ready(mb_req_ready),
        .host_rvalid(mb_rvalid),
        .host_rdata(mb_rdata),
        .mailbox_req_valid(mbx_req_valid),
        .mailbox_we(mbx_we),
        .mailbox_addr(mbx_addr),
        .mailbox_wstrb(mbx_wstrb),
        .mailbox_wdata(mbx_wdata),
        .mailbox_rready(mbx_rready),
        .mailbox_req_ready(mbx_req_ready),
        .mailbox_rvalid(mbx_rvalid),
        .mailbox_rdata(mbx_rdata)
        );

    npu_schedunit_top u_sched(
        .clk(clk),
        .rst(rst),
        .bus_req_valid(sched_req_valid),
        .bus_we(sched_we),
        .bus_addr(sched_addr),
        .bus_wstrb(sched_wstrb),
        .bus_wdata(sched_wdata),
        .bus_rready(sched_rready),
        .bus_req_ready(sched_req_ready),
        .bus_rvalid(sched_rvalid),
        .bus_rdata(sched_rdata),
        .evt({14'd0, vec_irq, mac_irq}),
        .m_req_ready(fab_req_ready),
        .m_rvalid(fab_rvalid),
        .m_rdata(fab_rdata),
        .m_req_valid(fab_req_valid),
        .m_we(fab_we),
        .m_addr(fab_addr),
        .m_wstrb(fab_wstrb),
        .m_wdata(fab_wdata),
        .m_rready(fab_rready)
        );

    npu_fabric u_fabric(
        .clk(clk),
        .rst(rst),
        .m_req_valid(fab_req_valid),
        .m_req_ready(fab_req_ready),
        .m_we(fab_we),
        .m_addr(fab_addr),
        .m_wstrb(fab_wstrb),
        .m_wdata(fab_wdata),
        .m_rvalid(fab_rvalid),
        .m_rready(fab_rready),
        .m_rdata(fab_rdata),
        .ub_req_ready(ub_req_ready),
        .ub_rvalid(ub_rvalid),
        .ub_rdata(ub_rdata),
        .ub_req_valid(ub_req_valid),
        .ub_we(ub_we),
        .ub_addr(ub_addr),
        .ub_wstrb(ub_wstrb),
        .ub_wdata(ub_wdata),
        .ub_rready(ub_rready),
        .mac_req_ready(mac_req_ready),
        .mac_rvalid(mac_rvalid),
        .mac_rdata(mac_rdata),
        .mac_req_valid(mac_req_valid),
        .mac_we(mac_we),
        .mac_addr(mac_addr),
        .mac_wstrb(mac_wstrb),
        .mac_wdata(mac_wdata),
        .mac_rready(mac_rready),
        .vec_req_ready(vec_req_ready),
        .vec_rvalid(vec_rvalid),
        .vec_rdata(vec_rdata),
        .vec_req_valid(vec_req_valid),
        .vec_we(vec_we),
        .vec_addr(vec_addr),
        .vec_wstrb(vec_wstrb),
        .vec_wdata(vec_wdata),
        .vec_rready(vec_rready),
        .mailbox_req_ready(mbx_req_ready),
        .mailbox_rvalid(mbx_rvalid),
        .mailbox_rdata(mbx_rdata),
        .mailbox_req_valid(mbx_req_valid),
        .mailbox_we(mbx_we),
        .mailbox_addr(mbx_addr),
        .mailbox_wstrb(mbx_wstrb),
        .mailbox_wdata(mbx_wdata),
        .mailbox_rready(mbx_rready)
        );

    npu_ubuffer u_ubuffer(
        .clk(clk),
        .rst(rst),
        .ub_addr(ub_addr),
        .ub_we(ub_we),
        .ub_wstrb(ub_wstrb),
        .ub_wdata(ub_wdata),
        .ub_req_valid(ub_req_valid),
        .ub_rready(ub_rready),
        .ub_req_ready(ub_req_ready),
        .ub_rvalid(ub_rvalid),
        .ub_rdata(ub_rdata)
        );

    npu_mac_top u_mac(
        .clk(clk),
        .rst(rst),
        .bus_req_valid(mac_req_valid),
        .bus_rready(mac_rready),
        .bus_we(mac_we),
        .bus_addr(mac_addr),
        .bus_wstrb(mac_wstrb),
        .bus_wdata(mac_wdata),
        .bus_rvalid(mac_rvalid),
        .bus_req_ready(mac_req_ready),
        .bus_rdata(mac_rdata),
        .c_reg(mac_c_reg),
        .irq(mac_irq)
        );

    npu_vec_top u_vec(
        .clk(clk),
        .rst(rst),
        .bus_req_valid(vec_req_valid),
        .bus_rready(vec_rready),
        .bus_we(vec_we),
        .bus_addr(vec_addr),
        .bus_wstrb(vec_wstrb),
        .bus_wdata(vec_wdata),
        .bus_req_ready(vec_req_ready),
        .bus_rvalid(vec_rvalid),
        .bus_rdata(vec_rdata),
        .irq(vec_irq)
        );
endmodule
