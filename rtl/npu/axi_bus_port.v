`timescale 1ns / 1ps

module axi_bus_port(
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
    output reg awready,
    output reg wready,
    output reg [1:0] bresp,
    output reg bvalid,
    output reg arready,
    output reg [31:0] rdata,
    output reg [1:0] rresp,
    output reg rvalid,
    // ==================== npu_ubus master (to npu_mac_top) ====================
    input m_req_ready,
    input m_rvalid,
    input [127:0] m_rdata,
    output reg m_req_valid,
    output reg m_we,
    output reg [11:0] m_addr,
    output reg [15:0] m_wstrb,
    output reg [127:0] m_wdata,
    output reg m_rready
    );

    localparam B_IDLE = 2'd0;
    localparam B_REQ  = 2'd1;
    localparam B_RWAIT= 2'd2;
    localparam B_RACK = 2'd3;

    reg [1:0] bstate;
    reg b_is_read;

    reg aw_got, w_got;
    reg [31:0] awaddr_r, wdata_r;
    reg w_pend;
    reg [11:0] w_addr_l;
    reg [31:0] w_data_l;

    reg r_pend;
    reg [11:0] r_addr_l;

    // write address mapping: A range -> FIFO push 0x040, B range -> 0x044, else low 12 bits
    always @(posedge clk) begin
        if(rst) begin
            awready <= 1'd0;
            wready <= 1'd0;
            bresp <= 2'd0;
            bvalid <= 1'd0;
            aw_got <= 1'd0;
            w_got <= 1'd0;
            awaddr_r <= 32'd0;
            wdata_r <= 32'd0;
            w_pend <= 1'd0;
            w_addr_l <= 12'd0;
            w_data_l <= 32'd0;
            arready <= 1'd0;
            rresp <= 2'd0;
            rvalid <= 1'd0;
            rdata <= 32'd0;
            r_pend <= 1'd0;
            r_addr_l <= 12'd0;
            m_req_valid <= 1'd0;
            m_we <= 1'd0;
            m_addr <= 12'd0;
            m_wstrb <= 16'd0;
            m_wdata <= 128'd0;
            m_rready <= 1'd0;
            bstate <= B_IDLE;
            b_is_read <= 1'd0;
        end
        else begin
            // ---------------- AXI-Lite write capture ----------------
            if(!w_pend && !bvalid) begin
                awready <= !aw_got && !(awvalid && awready);
                wready <= !w_got && !(wvalid && wready);
                if(awvalid && awready) begin
                    awaddr_r <= awaddr;
                    aw_got <= 1'd1;
                end
                if(wvalid && wready) begin
                    wdata_r <= wdata;
                    w_got <= 1'd1;
                end
                if((aw_got || (awvalid && awready)) &&
                   (w_got || (wvalid && wready))) begin
                    if(aw_got) begin
                        if(awaddr_r[11:0] >= 12'd256 && awaddr_r[11:0] <= 12'd508)
                            w_addr_l <= 12'd64;
                        else if(awaddr_r[11:0] >= 12'd512 && awaddr_r[11:0] <= 12'd764)
                            w_addr_l <= 12'd68;
                        else
                            w_addr_l <= awaddr_r[11:0];
                    end
                    else begin
                        if(awaddr[11:0] >= 12'd256 && awaddr[11:0] <= 12'd508)
                            w_addr_l <= 12'd64;
                        else if(awaddr[11:0] >= 12'd512 && awaddr[11:0] <= 12'd764)
                            w_addr_l <= 12'd68;
                        else
                            w_addr_l <= awaddr[11:0];
                    end
                    if(w_got) w_data_l <= wdata_r;
                    else w_data_l <= wdata;
                    w_pend <= 1'd1;
                    aw_got <= 1'd0;
                    w_got <= 1'd0;
                    awready <= 1'd0;
                    wready <= 1'd0;
                end
            end
            else begin
                awready <= 1'd0;
                wready <= 1'd0;
            end
            if(bvalid && bready) begin
                bvalid <= 1'd0;
            end

            // ---------------- AXI-Lite read capture ----------------
            if(arvalid && arready) begin
                r_addr_l <= araddr[11:0];
                r_pend <= 1'd1;
                arready <= 1'd0;
            end
            else if(!r_pend && !rvalid && !(arvalid && arready)) begin
                arready <= 1'd1;
            end
            else begin
                arready <= 1'd0;
            end
            if(rvalid && rready) begin
                rvalid <= 1'd0;
            end

            // ---------------- bus master FSM ----------------
            case(bstate)
                B_IDLE: begin
                    m_req_valid <= 1'd0;
                    m_we <= 1'd0;
                    m_wstrb <= 16'd0;
                    m_rready <= 1'd0;
                    if(w_pend) begin
                        m_req_valid <= 1'd1;
                        m_we <= 1'd1;
                        m_addr <= w_addr_l;
                        m_wdata <= {96'd0, w_data_l};
                        m_wstrb <= 16'b1111111111111111;
                        b_is_read <= 1'd0;
                        w_pend <= 1'd0;
                        bstate <= B_REQ;
                    end
                    else if(r_pend) begin
                        m_req_valid <= 1'd1;
                        m_we <= 1'd0;
                        m_addr <= r_addr_l;
                        m_wstrb <= 16'd0;
                        b_is_read <= 1'd1;
                        r_pend <= 1'd0;
                        bstate <= B_REQ;
                    end
                end
                B_REQ: begin
                    if(m_req_ready) begin
                        m_req_valid <= 1'd0;
                        if(b_is_read) begin
                            bstate <= B_RWAIT;
                        end
                        else begin
                            m_we <= 1'd0;
                            bresp <= 2'd0;
                            bvalid <= 1'd1;
                            bstate <= B_IDLE;
                        end
                    end
                end
                B_RWAIT: begin
                    if(m_rvalid) begin
                        m_rready <= 1'd1;
                        rdata <= m_rdata[31:0];
                        rresp <= 2'd0;
                        rvalid <= 1'd1;
                        bstate <= B_RACK;
                    end
                end
                default: begin // B_RACK
                    m_rready <= 1'd0;
                    bstate <= B_IDLE;
                end
            endcase
        end
    end
endmodule
