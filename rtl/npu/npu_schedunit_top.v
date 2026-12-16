`timescale 1ns / 1ps

module npu_schedunit_top(
    input clk, rst,
    // ==================== upstream: unified schedunit bus slave port ====================
    input bus_req_valid,
    input bus_we,
    input [11:0] bus_addr,
    input [3:0] bus_wstrb,
    input [31:0] bus_wdata,
    input bus_rready,
    output reg bus_req_ready,
    output reg bus_rvalid,
    output reg [31:0] bus_rdata,
    // ==================== event inputs ====================
    input [15:0] evt,
    // ==================== downstream: npu_fabric master port ====================
    input m_req_ready,
    input m_rvalid,
    input [127:0] m_rdata,
    output reg m_req_valid,
    output reg m_we,
    output reg [17:0] m_addr,
    output reg [15:0] m_wstrb,
    output reg [127:0] m_wdata,
    output reg m_rready
    );

    // local bus address map:
    //   0x000..0x7FF : instruction push (addr[2]: 0=low half, 1=high half)
    //   0x800..0xFFF : sched CSR (0x800=CTRL, 0x804=STATUS, 0x808=PACK_STRIDE)
    wire if_wr_ready;
    wire if_empty;
    wire if_full;
    wire [3:0] if_count;
    wire [63:0] if_rdata;
    wire if_pop;
    wire flush;
    wire [15:0] pack_stride;
    wire dec_busy;
    wire dec_done_set;
    wire uop_valid;
    wire uop_ready;
    wire uop_done;
    wire [2:0] uop_op;
    wire [2:0] uop_mode;
    wire [17:0] uop_src;
    wire [17:0] uop_dst;
    wire [12:0] uop_len;
    wire [31:0] uop_imm;
    wire [31:0] csr_rdata_i;
    wire dma_m_req_valid;
    wire dma_m_we;
    wire [17:0] dma_m_addr;
    wire [15:0] dma_m_wstrb;
    wire [127:0] dma_m_wdata;
    wire dma_m_rready;

    reg if_wr_valid;
    reg if_wr_half;
    reg [31:0] if_wr_wdata;
    reg csr_we_i;
    reg [7:0] csr_addr_i;
    reg [3:0] csr_wstrb_i;
    reg [31:0] csr_wdata_i;
    reg decode_ready;
    reg req_allow;

    always @(*) begin
        req_allow = (!bus_rvalid) || bus_rready;
        decode_ready = 1'b0;
        if(!rst && req_allow) begin
            if(bus_we && (bus_addr[11] == 1'b0)) begin
                decode_ready = if_wr_ready;
            end
            else begin
                decode_ready = 1'b1;
            end
        end
        bus_req_ready = decode_ready;

        if_wr_valid = bus_req_valid && bus_we && (bus_addr[11] == 1'b0) && req_allow;
        if_wr_half = bus_addr[2];
        if_wr_wdata = bus_wdata;

        csr_we_i = bus_req_valid && bus_req_ready && bus_we && (bus_addr[11] == 1'b1);
        csr_addr_i = bus_addr[7:0];
        csr_wstrb_i = bus_wstrb;
        csr_wdata_i = bus_wdata;

        m_req_valid = dma_m_req_valid;
        m_we = dma_m_we;
        m_addr = dma_m_addr;
        m_wstrb = dma_m_wstrb;
        m_wdata = dma_m_wdata;
        m_rready = dma_m_rready;
    end

    always @(posedge clk) begin
        if(rst) begin
            bus_rvalid <= 1'b0;
            bus_rdata <= 32'd0;
        end
        else begin
            if(bus_rvalid && bus_rready) begin
                bus_rvalid <= 1'b0;
            end
            if(bus_req_valid && bus_req_ready && !bus_we) begin
                if(bus_addr[11] == 1'b1) begin
                    bus_rdata <= csr_rdata_i;
                end
                else begin
                    bus_rdata <= 32'd0;
                end
                bus_rvalid <= 1'b1;
            end
        end
    end

    npu_sched_ififo u_ififo(
        .clk(clk),
        .rst(rst),
        .wr_valid(if_wr_valid),
        .wr_half(if_wr_half),
        .wr_wdata(if_wr_wdata),
        .flush(flush),
        .wr_ready(if_wr_ready),
        .pop(if_pop),
        .rdata(if_rdata),
        .empty(if_empty),
        .full(if_full),
        .count(if_count)
        );

    npu_sched_csr u_csr(
        .clk(clk),
        .rst(rst),
        .csr_we(csr_we_i),
        .csr_addr(csr_addr_i),
        .csr_wstrb(csr_wstrb_i),
        .csr_wdata(csr_wdata_i),
        .csr_rdata(csr_rdata_i),
        .busy(dec_busy),
        .done_set(dec_done_set),
        .if_full(if_full),
        .if_empty(if_empty),
        .flush(flush),
        .pack_stride(pack_stride)
        );

    npu_sched_decoder u_decoder(
        .clk(clk),
        .rst(rst),
        .instr(if_rdata),
        .instr_empty(if_empty),
        .flush(flush),
        .evt(evt),
        .uop_ready(uop_ready),
        .uop_done(uop_done),
        .instr_pop(if_pop),
        .uop_valid(uop_valid),
        .uop_op(uop_op),
        .uop_mode(uop_mode),
        .uop_src(uop_src),
        .uop_dst(uop_dst),
        .uop_len(uop_len),
        .uop_imm(uop_imm),
        .done_set(dec_done_set),
        .busy(dec_busy)
        );

    npu_sched_dma u_dma(
        .clk(clk),
        .rst(rst),
        .uop_valid(uop_valid),
        .uop_op(uop_op),
        .uop_mode(uop_mode),
        .uop_src(uop_src),
        .uop_dst(uop_dst),
        .uop_len(uop_len),
        .uop_imm(uop_imm),
        .pack_stride(pack_stride),
        .uop_ready(uop_ready),
        .uop_done(uop_done),
        .m_req_ready(m_req_ready),
        .m_rvalid(m_rvalid),
        .m_rdata(m_rdata),
        .m_req_valid(dma_m_req_valid),
        .m_we(dma_m_we),
        .m_addr(dma_m_addr),
        .m_wstrb(dma_m_wstrb),
        .m_wdata(dma_m_wdata),
        .m_rready(dma_m_rready)
        );
endmodule
