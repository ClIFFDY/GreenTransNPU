`timescale 1ns / 1ps

module npu_fabric(
    input clk, rst,
    // ==================== master upstream (npu_schedunit) ====================
    input m_req_valid,
    input m_we,
    input [17:0] m_addr,
    input [15:0] m_wstrb,
    input [127:0] m_wdata,
    input m_rready,
    output reg m_req_ready,
    output reg m_rvalid,
    output reg [127:0] m_rdata,
    // ==================== slave 0: unified buffer 0x00000..0x1FFFF ====================
    input ub_req_ready,
    input ub_rvalid,
    input [127:0] ub_rdata,
    output reg ub_req_valid,
    output reg ub_we,
    output reg [16:0] ub_addr,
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
    // ==================== slave 3: host loader 0x22000..0x22FFF ====================
    input host_req_ready,
    input host_rvalid,
    input [127:0] host_rdata,
    output reg host_req_valid,
    output reg host_we,
    output reg [11:0] host_addr,
    output reg [15:0] host_wstrb,
    output reg [127:0] host_wdata,
    output reg host_rready
    );

    reg [1:0] sel;
    reg sel_valid;
    reg rd_pending;
    reg [1:0] rd_owner;

    // address decode: output owner of current m_addr
    always @(*) begin
        sel = 2'd0;
        sel_valid = 1'b0;
        if(rst) begin
            sel = 2'd0;
            sel_valid = 1'b0;
        end
        else if(m_addr[17] == 1'b0) begin
            sel = 2'd0;
            sel_valid = 1'b1;
        end
        else if(m_addr[17:12] == 6'd32) begin
            sel = 2'd1;
            sel_valid = 1'b1;
        end
        else if(m_addr[17:12] == 6'd33) begin
            sel = 2'd2;
            sel_valid = 1'b1;
        end
        else if(m_addr[17:12] == 6'd34) begin
            sel = 2'd3;
            sel_valid = 1'b1;
        end
    end

    // read response routing
    always @(*) begin
        m_rvalid = 1'b0;
        m_rdata = 128'd0;
        ub_rready = 1'b0;
        mac_rready = 1'b0;
        vec_rready = 1'b0;
        host_rready = 1'b0;
        if(rd_pending) begin
            case(rd_owner)
                2'd0: begin
                    m_rvalid = ub_rvalid;
                    ub_rready = m_rready;
                    m_rdata = ub_rdata;
                end
                2'd1: begin
                    m_rvalid = mac_rvalid;
                    mac_rready = m_rready;
                    m_rdata = mac_rdata;
                end
                2'd2: begin
                    m_rvalid = vec_rvalid;
                    vec_rready = m_rready;
                    m_rdata = vec_rdata;
                end
                default: begin
                    m_rvalid = host_rvalid;
                    host_rready = m_rready;
                    m_rdata = host_rdata;
                end
            endcase
        end
    end

    // request forwarding to decoded slave
    always @(*) begin
        m_req_ready = 1'b0;
        ub_req_valid = 1'b0;
        ub_we = 1'b0;
        ub_addr = 17'd0;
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
        host_req_valid = 1'b0;
        host_we = 1'b0;
        host_addr = 12'd0;
        host_wstrb = 16'd0;
        host_wdata = 128'd0;

        if(sel_valid && (!rd_pending || (m_rready && ((rd_owner == 2'd0 && ub_rvalid) || (rd_owner == 2'd1 && mac_rvalid) || (rd_owner == 2'd2 && vec_rvalid) || (rd_owner == 2'd3 && host_rvalid))))) begin
            case(sel)
                2'd0: begin
                    ub_req_valid = m_req_valid;
                    ub_we = m_we;
                    ub_addr = m_addr[16:0];
                    ub_wstrb = m_wstrb;
                    ub_wdata = m_wdata;
                    m_req_ready = ub_req_ready;
                end
                2'd1: begin
                    mac_req_valid = m_req_valid;
                    mac_we = m_we;
                    mac_addr = m_addr[11:0];
                    mac_wstrb = m_wstrb;
                    mac_wdata = m_wdata;
                    m_req_ready = mac_req_ready;
                end
                2'd2: begin
                    vec_req_valid = m_req_valid;
                    vec_we = m_we;
                    vec_addr = m_addr[11:0];
                    vec_wstrb = m_wstrb;
                    vec_wdata = m_wdata;
                    m_req_ready = vec_req_ready;
                end
                default: begin
                    host_req_valid = m_req_valid;
                    host_we = m_we;
                    host_addr = m_addr[11:0];
                    host_wstrb = m_wstrb;
                    host_wdata = m_wdata;
                    m_req_ready = host_req_ready;
                end
            endcase
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            rd_pending <= 1'b0;
            rd_owner <= 2'd0;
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
