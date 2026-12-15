`timescale 1ns / 1ps

module axi_bus_port(
    input clk, rst,
    //
    input [31:0] awaddr,
    input [2:0] awprot,
    input awvalid,
    output reg awready,
    input [31:0] wdata,
    input [3:0] wstrb,
    input wvalid,
    output reg wready,
    output reg [1:0] bresp,
    output reg bvalid,
    input bready,
    input [31:0] araddr,
    input [2:0] arprot,
    input arvalid,
    output reg arready,
    output reg [31:0] rdata,
    output reg [1:0] rresp,
    output reg rvalid,
    input rready,
    //
    output reg start,
    output reg [3:0] k_chunks,
    output reg done_clr,
    output reg we_a,
    output reg [5:0] waddr_a,
    output reg [31:0] wdata_a,
    output reg we_b,
    output reg [5:0] waddr_b,
    output reg [31:0] wdata_b,
    input [31:0] status,
    input [511:0] c_reg
    );

    localparam W_IDLE = 1'd0;
    localparam W_RESP = 1'd1;
    localparam R_IDLE = 1'd0;
    localparam R_RESP = 1'd1;

    reg aw_got;
    reg w_got;
    reg [31:0] awaddr_r;
    reg [31:0] wdata_r;
    reg [11:0] addr_eff;
    reg [31:0] data_eff;
    reg wr_state;

    always @(*) begin
        if(aw_got) begin
            addr_eff = awaddr_r[11:0];
        end
        else begin
            addr_eff = awaddr[11:0];
        end
        if(w_got) begin
            data_eff = wdata_r;
        end
        else begin
            data_eff = wdata;
        end
    end

    // 写通道：握手当拍译码分发 -> BRESP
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
            wr_state <= W_IDLE;
            start <= 1'd0;
            k_chunks <= 4'd1;
            done_clr <= 1'd0;
            we_a <= 1'd0;
            we_b <= 1'd0;
            waddr_a <= 6'd0;
            waddr_b <= 6'd0;
            wdata_a <= 32'd0;
            wdata_b <= 32'd0;
        end
        else begin
            start <= 1'd0;
            done_clr <= 1'd0;
            we_a <= 1'd0;
            we_b <= 1'd0;

            if(wr_state == W_IDLE) begin
                bvalid <= 1'd0;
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
                    if(addr_eff == 12'd0) begin
                        k_chunks <= data_eff[4:1];
                        if(data_eff[0]) begin
                            start <= 1'd1;
                            done_clr <= 1'd1;
                        end
                    end
                    else if(addr_eff == 12'd4) begin
                        if(data_eff[0]) begin
                            done_clr <= 1'd1;
                        end
                    end
                    else if(addr_eff >= 12'd256 && addr_eff <= 12'd508) begin
                        we_a <= 1'd1;
                        waddr_a <= (addr_eff - 12'd256) >> 2;
                        wdata_a <= data_eff;
                    end
                    else if(addr_eff >= 12'd512 && addr_eff <= 12'd764) begin
                        we_b <= 1'd1;
                        waddr_b <= (addr_eff - 12'd512) >> 2;
                        wdata_b <= data_eff;
                    end
                    bresp <= 2'd0;
                    bvalid <= 1'd1;
                    aw_got <= 1'd0;
                    w_got <= 1'd0;
                    awready <= 1'd0;
                    wready <= 1'd0;
                    wr_state <= W_RESP;
                end
            end
            else begin
                if(bready) begin
                    bvalid <= 1'd0;
                    wr_state <= W_IDLE;
                end
            end
        end
    end

    reg rd_state;

    // 读通道：AR 握手当拍译码读出 -> RVALID
    always @(posedge clk) begin
        if(rst) begin
            arready <= 1'd0;
            rvalid <= 1'd0;
            rresp <= 2'd0;
            rdata <= 32'd0;
            rd_state <= R_IDLE;
        end
        else if(rd_state == R_IDLE) begin
            arready <= 1'd1;
            if(arvalid && arready) begin
                rdata <= 32'd0;
                if(araddr[11:0] == 12'd4) begin
                    rdata <= status;
                end
                else if(araddr[11:0] >= 12'd768 && araddr[11:0] <= 12'd828) begin
                    rdata <= c_reg[((araddr[11:0] - 12'd768) >> 2)*32 +: 32];
                end
                rresp <= 2'd0;
                rvalid <= 1'd1;
                arready <= 1'd0;
                rd_state <= R_RESP;
            end
        end
        else begin
            if(rready) begin
                rvalid <= 1'd0;
                rd_state <= R_IDLE;
            end
        end
    end
endmodule
