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
    // ==================== downstream group 0: mailbox host port (32-bit) ====================
    input mb_req_ready,
    input mb_rvalid,
    input [31:0] mb_rdata,
    output reg mb_req_valid,
    output reg mb_we,
    output reg [11:0] mb_addr,
    output reg [3:0] mb_wstrb,
    output reg [31:0] mb_wdata,
    output reg mb_rready,
    // ==================== downstream group 1: schedunit bus port (32-bit) ====================
    input sched_req_ready,
    input sched_rvalid,
    input [31:0] sched_rdata,
    output reg sched_req_valid,
    output reg sched_we,
    output reg [11:0] sched_addr,
    output reg [3:0] sched_wstrb,
    output reg [31:0] sched_wdata,
    output reg sched_rready
    );

    localparam B_IDLE = 2'd0;
    localparam B_REQ  = 2'd1;
    localparam B_RWAIT= 2'd2;
    localparam B_RACK = 2'd3;

    reg [1:0] bstate;
    reg b_is_read;
    reg req_tgt;

    reg aw_got, w_got;
    reg [31:0] awaddr_r, wdata_r;
    reg [3:0] wstrb_r;
    reg w_pend;
    reg [11:0] w_addr_l;
    reg [31:0] w_data_l;
    reg [3:0] w_strb_l;
    reg w_tgt_l;

    reg r_pend;
    reg [11:0] r_addr_l;
    reg r_tgt_l;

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
            wstrb_r <= 4'd0;
            w_pend <= 1'd0;
            w_addr_l <= 12'd0;
            w_data_l <= 32'd0;
            w_strb_l <= 4'd0;
            w_tgt_l <= 1'd0;
            arready <= 1'd0;
            rresp <= 2'd0;
            rvalid <= 1'd0;
            rdata <= 32'd0;
            r_pend <= 1'd0;
            r_addr_l <= 12'd0;
            r_tgt_l <= 1'd0;
            mb_req_valid <= 1'd0;
            mb_we <= 1'd0;
            mb_addr <= 12'd0;
            mb_wstrb <= 4'd0;
            mb_wdata <= 32'd0;
            mb_rready <= 1'd0;
            sched_req_valid <= 1'd0;
            sched_we <= 1'd0;
            sched_addr <= 12'd0;
            sched_wstrb <= 4'd0;
            sched_wdata <= 32'd0;
            sched_rready <= 1'd0;
            bstate <= B_IDLE;
            b_is_read <= 1'd0;
            req_tgt <= 1'd0;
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
                    wstrb_r <= wstrb;
                    w_got <= 1'd1;
                end
                if((aw_got || (awvalid && awready)) &&
                   (w_got || (wvalid && wready))) begin
                    if(aw_got) begin
                        w_addr_l <= awaddr_r[11:0];
                        w_tgt_l <= awaddr_r[12];
                    end
                    else begin
                        w_addr_l <= awaddr[11:0];
                        w_tgt_l <= awaddr[12];
                    end
                    if(w_got) begin
                        w_data_l <= wdata_r;
                        w_strb_l <= wstrb_r;
                    end
                    else begin
                        w_data_l <= wdata;
                        w_strb_l <= wstrb;
                    end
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
                r_tgt_l <= araddr[12];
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

            // ---------------- downstream master FSM ----------------
            case(bstate)
                B_IDLE: begin
                    mb_req_valid <= 1'd0;
                    mb_we <= 1'd0;
                    mb_wstrb <= 4'd0;
                    mb_rready <= 1'd0;
                    sched_req_valid <= 1'd0;
                    sched_we <= 1'd0;
                    sched_wstrb <= 4'd0;
                    sched_rready <= 1'd0;
                    if(w_pend) begin
                        if(w_tgt_l == 1'b0) begin
                            mb_req_valid <= 1'd1;
                            mb_we <= 1'd1;
                            mb_addr <= w_addr_l;
                            mb_wstrb <= w_strb_l;
                            mb_wdata <= w_data_l;
                        end
                        else begin
                            sched_req_valid <= 1'd1;
                            sched_we <= 1'd1;
                            sched_addr <= w_addr_l;
                            sched_wstrb <= w_strb_l;
                            sched_wdata <= w_data_l;
                        end
                        req_tgt <= w_tgt_l;
                        b_is_read <= 1'd0;
                        w_pend <= 1'd0;
                        bstate <= B_REQ;
                    end
                    else if(r_pend) begin
                        if(r_tgt_l == 1'b0) begin
                            mb_req_valid <= 1'd1;
                            mb_we <= 1'd0;
                            mb_addr <= r_addr_l;
                            mb_wstrb <= 4'd0;
                            mb_wdata <= 32'd0;
                        end
                        else begin
                            sched_req_valid <= 1'd1;
                            sched_we <= 1'd0;
                            sched_addr <= r_addr_l;
                            sched_wstrb <= 4'd0;
                            sched_wdata <= 32'd0;
                        end
                        req_tgt <= r_tgt_l;
                        b_is_read <= 1'd1;
                        r_pend <= 1'd0;
                        bstate <= B_REQ;
                    end
                end
                B_REQ: begin
                    if(req_tgt == 1'b0) begin
                        if(mb_req_ready) begin
                            mb_req_valid <= 1'd0;
                            if(b_is_read) begin
                                bstate <= B_RWAIT;
                            end
                            else begin
                                mb_we <= 1'd0;
                                bresp <= 2'd0;
                                bvalid <= 1'd1;
                                bstate <= B_IDLE;
                            end
                        end
                    end
                    else begin
                        if(sched_req_ready) begin
                            sched_req_valid <= 1'd0;
                            if(b_is_read) begin
                                bstate <= B_RWAIT;
                            end
                            else begin
                                sched_we <= 1'd0;
                                bresp <= 2'd0;
                                bvalid <= 1'd1;
                                bstate <= B_IDLE;
                            end
                        end
                    end
                end
                B_RWAIT: begin
                    if(req_tgt == 1'b0) begin
                        if(mb_rvalid) begin
                            mb_rready <= 1'd1;
                            rdata <= mb_rdata;
                            rresp <= 2'd0;
                            rvalid <= 1'd1;
                            bstate <= B_RACK;
                        end
                    end
                    else begin
                        if(sched_rvalid) begin
                            sched_rready <= 1'd1;
                            rdata <= sched_rdata;
                            rresp <= 2'd0;
                            rvalid <= 1'd1;
                            bstate <= B_RACK;
                        end
                    end
                end
                default: begin // B_RACK
                    if(req_tgt == 1'b0) begin
                        mb_rready <= 1'd0;
                    end
                    else begin
                        sched_rready <= 1'd0;
                    end
                    bstate <= B_IDLE;
                end
            endcase
        end
    end
endmodule
