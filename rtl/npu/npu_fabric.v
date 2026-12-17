`timescale 1ns / 1ps

module npu_fabric(
    input clk, rst,
    // ==================== master upstream (npu_schedunit) ====================
    input m_req_valid,
    input m_we,
    input [19:0] m_addr,
    input [15:0] m_wstrb,
    input [127:0] m_wdata,
    input m_rready,
    output reg m_req_ready,
    output reg m_rvalid,
    output reg [127:0] m_rdata,
    // ==================== slave 0: unified buffer 512KB ====================
    input ub_req_ready,
    input ub_rvalid,
    input [127:0] ub_rdata,
    output reg ub_req_valid,
    output reg ub_we,
    output reg [18:0] ub_addr,
    output reg [15:0] ub_wstrb,
    output reg [127:0] ub_wdata,
    output reg ub_rready,
    // ==================== slave 1: MAC CSR 0x20000..0x20FFF ====================
    input mac_req_ready,
    input mac_rvalid,
    input [127:0] mac_rdata,
    output reg mac_req_valid,
    output reg mac_we,
    output reg [11:0] mac_addr,
    output reg [15:0] mac_wstrb,
    output reg [127:0] mac_wdata,
    output reg mac_rready,
    // ==================== slave 2: vector unit 0x21000..0x21FFF ====================
    input vec_req_ready,
    input vec_rvalid,
    input [127:0] vec_rdata,
    output reg vec_req_valid,
    output reg vec_we,
    output reg [11:0] vec_addr,
    output reg [15:0] vec_wstrb,
    output reg [127:0] vec_wdata,
    output reg vec_rready,
    // ==================== slave 3: host mailbox 0x22000..0x22FFF ====================
    input mailbox_req_ready,
    input mailbox_rvalid,
    input [127:0] mailbox_rdata,
    output reg mailbox_req_valid,
    output reg mailbox_we,
    output reg [11:0] mailbox_addr,
    output reg [15:0] mailbox_wstrb,
    output reg [127:0] mailbox_wdata,
    output reg mailbox_rready,
    // ==================== slave 4: AXI master DMA CSR 0x23000..0x23FFF ====================
    input axi_dma_req_ready,
    input axi_dma_rvalid,
    input [127:0] axi_dma_rdata,
    output reg axi_dma_req_valid,
    output reg axi_dma_we,
    output reg [11:0] axi_dma_addr,
    output reg [15:0] axi_dma_wstrb,
    output reg [127:0] axi_dma_wdata,
    output reg axi_dma_rready
    );

    // Address map (20-bit byte address):
    //   UB low window  : 0x00000..0x1FFFF -> UB offset 0x00000..0x1FFFF
    //   legacy MMIO    : 0x20000..0x22FFF -> MAC/VEC/mailbox (unchanged)
    //   AXI DMA CSR    : 0x23000..0x23FFF -> npu_axi_dma CSR slave
    //   UB high window : 0x40000..0x9FFFF -> UB offset 0x20000..0x7FFFF
    localparam UB_LOW_LIMIT  = 20'd131072;
    localparam UB_HIGH_BASE  = 20'd262144;
    localparam UB_HIGH_LIMIT = 20'd655360;
    localparam UB_HIGH_OFF   = 20'd131072;

    reg [2:0] sel;
    reg sel_valid;
    reg ub_high;
    reg rd_pending;
    reg [2:0] rd_owner;

    always @(*) begin
        sel = 3'd0;
        sel_valid = 1'b0;
        ub_high = 1'b0;
        if(rst) begin
            sel = 3'd0;
            sel_valid = 1'b0;
            ub_high = 1'b0;
        end
        else if(m_addr < UB_LOW_LIMIT) begin
            sel = 3'd0;
            sel_valid = 1'b1;
            ub_high = 1'b0;
        end
        else if((m_addr >= UB_HIGH_BASE) && (m_addr < UB_HIGH_LIMIT)) begin
            sel = 3'd0;
            sel_valid = 1'b1;
            ub_high = 1'b1;
        end
        else if(m_addr[19:12] == 8'd32) begin
            sel = 3'd1;
            sel_valid = 1'b1;
        end
        else if(m_addr[19:12] == 8'd33) begin
            sel = 3'd2;
            sel_valid = 1'b1;
        end
        else if(m_addr[19:12] == 8'd34) begin
            sel = 3'd3;
            sel_valid = 1'b1;
        end
        else if(m_addr[19:12] == 8'd35) begin
            sel = 3'd4;
            sel_valid = 1'b1;
        end
    end

    always @(*) begin
        m_rvalid = 1'b0;
        m_rdata = 128'd0;
        ub_rready = 1'b0;
        mac_rready = 1'b0;
        vec_rready = 1'b0;
        mailbox_rready = 1'b0;
        axi_dma_rready = 1'b0;
        if(rd_pending) begin
            case(rd_owner)
                3'd0: begin
                    m_rvalid = ub_rvalid;
                    ub_rready = m_rready;
                    m_rdata = ub_rdata;
                end
                3'd1: begin
                    m_rvalid = mac_rvalid;
                    mac_rready = m_rready;
                    m_rdata = mac_rdata;
                end
                3'd2: begin
                    m_rvalid = vec_rvalid;
                    vec_rready = m_rready;
                    m_rdata = vec_rdata;
                end
                3'd3: begin
                    m_rvalid = mailbox_rvalid;
                    mailbox_rready = m_rready;
                    m_rdata = mailbox_rdata;
                end
                default: begin
                    m_rvalid = axi_dma_rvalid;
                    axi_dma_rready = m_rready;
                    m_rdata = axi_dma_rdata;
                end
            endcase
        end
    end

    always @(*) begin
        m_req_ready = 1'b0;
        ub_req_valid = 1'b0;
        ub_we = 1'b0;
        ub_addr = 19'd0;
        ub_wstrb = 16'd0;
        ub_wdata = 128'd0;
        mac_req_valid = 1'b0;
        mac_we = 1'b0;
        mac_addr = 12'd0;
        mac_wstrb = 16'd0;
        mac_wdata = 128'd0;
        vec_req_valid = 1'b0;
        vec_we = 1'b0;
        vec_addr = 12'd0;
        vec_wstrb = 16'd0;
        vec_wdata = 128'd0;
        mailbox_req_valid = 1'b0;
        mailbox_we = 1'b0;
        mailbox_addr = 12'd0;
        mailbox_wstrb = 16'd0;
        mailbox_wdata = 128'd0;
        axi_dma_req_valid = 1'b0;
        axi_dma_we = 1'b0;
        axi_dma_addr = 12'd0;
        axi_dma_wstrb = 16'd0;
        axi_dma_wdata = 128'd0;

        if(sel_valid && (!rd_pending || (m_rready && ((rd_owner == 3'd0 && ub_rvalid) || (rd_owner == 3'd1 && mac_rvalid) || (rd_owner == 3'd2 && vec_rvalid) || (rd_owner == 3'd3 && mailbox_rvalid) || (rd_owner == 3'd4 && axi_dma_rvalid))))) begin
            case(sel)
                3'd0: begin
                    ub_req_valid = m_req_valid;
                    ub_we = m_we;
                    if(ub_high) begin
                        ub_addr = m_addr - UB_HIGH_OFF;
                    end
                    else begin
                        ub_addr = m_addr[18:0];
                    end
                    ub_wstrb = m_wstrb;
                    ub_wdata = m_wdata;
                    m_req_ready = ub_req_ready;
                end
                3'd1: begin
                    mac_req_valid = m_req_valid;
                    mac_we = m_we;
                    mac_addr = m_addr[11:0];
                    mac_wstrb = m_wstrb;
                    mac_wdata = m_wdata;
                    m_req_ready = mac_req_ready;
                end
                3'd2: begin
                    vec_req_valid = m_req_valid;
                    vec_we = m_we;
                    vec_addr = m_addr[11:0];
                    vec_wstrb = m_wstrb;
                    vec_wdata = m_wdata;
                    m_req_ready = vec_req_ready;
                end
                3'd3: begin
                    mailbox_req_valid = m_req_valid;
                    mailbox_we = m_we;
                    mailbox_addr = m_addr[11:0];
                    mailbox_wstrb = m_wstrb;
                    mailbox_wdata = m_wdata;
                    m_req_ready = mailbox_req_ready;
                end
                default: begin
                    axi_dma_req_valid = m_req_valid;
                    axi_dma_we = m_we;
                    axi_dma_addr = m_addr[11:0];
                    axi_dma_wstrb = m_wstrb;
                    axi_dma_wdata = m_wdata;
                    m_req_ready = axi_dma_req_ready;
                end
            endcase
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            rd_pending <= 1'b0;
            rd_owner <= 3'd0;
        end
        else begin
            if(m_rvalid && m_rready) begin
                rd_pending <= 1'b0;
            end
            if(m_req_valid && m_req_ready && !m_we) begin
                rd_pending <= 1'b1;
                rd_owner <= sel;
            end
        end
    end
endmodule
