`timescale 1ns / 1ps

module axi_bus_port(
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
    output reg awready,
    output reg wready,
    output reg [11:0] bid,
    output reg [1:0] bresp,
    output reg bvalid,
    output reg arready,
    output reg [11:0] rid,
    output reg [31:0] rdata,
    output reg [1:0] rresp,
    output reg rlast,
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

    localparam ST_IDLE   = 3'd0;
    localparam ST_W_RECV = 3'd1;
    localparam ST_B_RESP = 3'd2;
    localparam ST_R_REQ  = 3'd3;
    localparam ST_R_WAIT = 3'd4;
    localparam ST_R_OUT  = 3'd5;

    reg [2:0] state;
    reg [11:0] wr_id;
    reg [31:0] wr_addr;
    reg [3:0] wr_len;
    reg [3:0] wr_rem;
    reg [2:0] wr_size;
    reg [1:0] wr_burst;
    reg [11:0] rd_id;
    reg [31:0] rd_addr;
    reg [3:0] rd_len;
    reg [3:0] rd_rem;
    reg [2:0] rd_size;
    reg [1:0] rd_burst;
    reg [31:0] rd_hold;

    function [31:0] burst_next;
        input [31:0] addr;
        input [2:0] size;
        input [1:0] burst;
        input [3:0] len;
        reg [31:0] step;
        reg [31:0] total;
        reg [31:0] mask;
        reg [31:0] base;
        reg [31:0] off;
        begin
            step = 32'd1 << size;
            if(burst == 2'b00) begin
                burst_next = addr;
            end
            else if(burst == 2'b10) begin
                total = step * ({28'd0, len} + 32'd1);
                mask = total - 32'd1;
                base = addr & (~mask);
                off = (addr - base + step) & mask;
                burst_next = base + off;
            end
            else begin
                burst_next = addr + step;
            end
        end
    endfunction

    always @(*) begin
        awready = 1'b0;
        wready = 1'b0;
        bid = wr_id;
        bresp = 2'b00;
        bvalid = 1'b0;
        arready = 1'b0;
        rid = rd_id;
        rdata = rd_hold;
        rresp = 2'b00;
        rlast = 1'b0;
        rvalid = 1'b0;
        mb_req_valid = 1'b0;
        mb_we = 1'b0;
        mb_addr = 12'd0;
        mb_wstrb = 4'd0;
        mb_wdata = 32'd0;
        mb_rready = 1'b0;
        sched_req_valid = 1'b0;
        sched_we = 1'b0;
        sched_addr = 12'd0;
        sched_wstrb = 4'd0;
        sched_wdata = 32'd0;
        sched_rready = 1'b0;

        case(state)
            ST_IDLE: begin
                awready = 1'b1;
                arready = !awvalid;
            end
            ST_W_RECV: begin
                if(wr_addr[12] == 1'b0) begin
                    mb_req_valid = wvalid;
                    mb_we = 1'b1;
                    mb_addr = wr_addr[11:0];
                    mb_wstrb = wstrb;
                    mb_wdata = wdata;
                    wready = mb_req_ready;
                end
                else begin
                    sched_req_valid = wvalid;
                    sched_we = 1'b1;
                    sched_addr = wr_addr[11:0];
                    sched_wstrb = wstrb;
                    sched_wdata = wdata;
                    wready = sched_req_ready;
                end
            end
            ST_B_RESP: begin
                bid = wr_id;
                bresp = 2'b00;
                bvalid = 1'b1;
            end
            ST_R_REQ: begin
                if(rd_addr[12] == 1'b0) begin
                    mb_req_valid = 1'b1;
                    mb_we = 1'b0;
                    mb_addr = rd_addr[11:0];
                    mb_wstrb = 4'd0;
                    mb_wdata = 32'd0;
                end
                else begin
                    sched_req_valid = 1'b1;
                    sched_we = 1'b0;
                    sched_addr = rd_addr[11:0];
                    sched_wstrb = 4'd0;
                    sched_wdata = 32'd0;
                end
            end
            ST_R_WAIT: begin
                if(rd_addr[12] == 1'b0) begin
                    mb_rready = 1'b1;
                end
                else begin
                    sched_rready = 1'b1;
                end
            end
            ST_R_OUT: begin
                rid = rd_id;
                rdata = rd_hold;
                rresp = 2'b00;
                rlast = (rd_rem == 4'd0);
                rvalid = 1'b1;
            end
            default: begin
            end
        endcase
    end

    always @(posedge clk) begin
        if(rst) begin
            state <= ST_IDLE;
            wr_id <= 12'd0;
            wr_addr <= 32'd0;
            wr_len <= 4'd0;
            wr_rem <= 4'd0;
            wr_size <= 3'd0;
            wr_burst <= 2'd0;
            rd_id <= 12'd0;
            rd_addr <= 32'd0;
            rd_len <= 4'd0;
            rd_rem <= 4'd0;
            rd_size <= 3'd0;
            rd_burst <= 2'd0;
            rd_hold <= 32'd0;
        end
        else begin
            case(state)
                ST_IDLE: begin
                    if(awvalid && awready) begin
                        wr_id <= awid;
                        wr_addr <= awaddr;
                        wr_len <= awlen;
                        wr_rem <= awlen;
                        wr_size <= awsize;
                        wr_burst <= awburst;
                        state <= ST_W_RECV;
                    end
                    else if(arvalid && arready) begin
                        rd_id <= arid;
                        rd_addr <= araddr;
                        rd_len <= arlen;
                        rd_rem <= arlen;
                        rd_size <= arsize;
                        rd_burst <= arburst;
                        state <= ST_R_REQ;
                    end
                end
                ST_W_RECV: begin
                    if(wvalid && wready) begin
                        if(wr_rem == 4'd0) begin
                            state <= ST_B_RESP;
                        end
                        else begin
                            wr_rem <= wr_rem - 4'd1;
                            wr_addr <= burst_next(wr_addr, wr_size, wr_burst, wr_len);
                        end
                    end
                end
                ST_B_RESP: begin
                    if(bready) begin
                        state <= ST_IDLE;
                    end
                end
                ST_R_REQ: begin
                    if(((rd_addr[12] == 1'b0) && mb_req_ready) ||
                       ((rd_addr[12] == 1'b1) && sched_req_ready)) begin
                        state <= ST_R_WAIT;
                    end
                end
                ST_R_WAIT: begin
                    if(((rd_addr[12] == 1'b0) && mb_rvalid) ||
                       ((rd_addr[12] == 1'b1) && sched_rvalid)) begin
                        if(rd_addr[12] == 1'b0) begin
                            rd_hold <= mb_rdata;
                        end
                        else begin
                            rd_hold <= sched_rdata;
                        end
                        state <= ST_R_OUT;
                    end
                end
                ST_R_OUT: begin
                    if(rready) begin
                        if(rd_rem == 4'd0) begin
                            state <= ST_IDLE;
                        end
                        else begin
                            rd_rem <= rd_rem - 4'd1;
                            rd_addr <= burst_next(rd_addr, rd_size, rd_burst, rd_len);
                            state <= ST_R_REQ;
                        end
                    end
                end
                default: begin
                    state <= ST_IDLE;
                end
            endcase
        end
    end
endmodule
