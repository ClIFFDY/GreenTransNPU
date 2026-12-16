`timescale 1ns / 1ps

module npu_host_mailbox(
    input clk, rst,
    // ==================== upstream: host-side slave port (32-bit) ====================
    input host_req_valid,
    input host_we,
    input [11:0] host_addr,
    input [3:0] host_wstrb,
    input [31:0] host_wdata,
    input host_rready,
    output reg host_req_ready,
    output reg host_rvalid,
    output reg [31:0] host_rdata,
    // ==================== downstream: npu_ubus slave port (128-bit) ====================
    input mailbox_req_valid,
    input mailbox_we,
    input [11:0] mailbox_addr,
    input [15:0] mailbox_wstrb,
    input [127:0] mailbox_wdata,
    input mailbox_rready,
    output reg mailbox_req_ready,
    output reg mailbox_rvalid,
    output reg [127:0] mailbox_rdata
    );

    // 4KB shared mailbox = 256 words x 128 bit (16 bytes/word).
    // Host and internal ubus share one RAM access per cycle so the memory
    // can be inferred as a single-port byte-write BRAM.
    (*ramstyle = "block"*) reg [127:0] mem [0:255];
    integer b;

    reg host_can;
    reg mailbox_can;
    reg host_fire;
    reg mailbox_fire;

    // Internal memory access mux.
    reg op_wr;
    reg op_rd;
    reg [7:0] op_addr;
    reg [127:0] op_wdata;
    reg [15:0] op_wstrb;
    reg op_is_host;
    reg [1:0] op_lane;

    always @(*) begin
        host_can = (!host_rvalid) || host_rready;
        mailbox_can = (!mailbox_rvalid) || mailbox_rready;

        // Host has priority; mailbox is gated when host is actively requesting.
        if(rst) begin
            host_req_ready = 1'b0;
            mailbox_req_ready = 1'b0;
        end
        else begin
            host_req_ready = host_can;
            mailbox_req_ready = mailbox_can && !(host_req_valid && host_can);
        end

        host_fire = host_req_valid && host_req_ready;
        mailbox_fire = mailbox_req_valid && mailbox_req_ready;

        op_wr = 1'b0;
        op_rd = 1'b0;
        op_addr = 8'd0;
        op_wdata = 128'd0;
        op_wstrb = 16'd0;
        op_is_host = 1'b0;
        op_lane = 2'd0;

        if(host_fire) begin
            op_addr = host_addr[11:4];
            if(host_we) begin
                op_wr = 1'b1;
                op_wdata = {96'd0, host_wdata} << (host_addr[3:2] * 32);
                op_wstrb = {12'd0, host_wstrb} << (host_addr[3:2] * 4);
            end
            else begin
                op_rd = 1'b1;
                op_is_host = 1'b1;
                op_lane = host_addr[3:2];
            end
        end
        else if(mailbox_fire) begin
            op_addr = mailbox_addr[11:4];
            if(mailbox_we) begin
                op_wr = 1'b1;
                op_wdata = mailbox_wdata;
                op_wstrb = mailbox_wstrb;
            end
            else begin
                op_rd = 1'b1;
                op_is_host = 1'b0;
            end
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            host_rvalid <= 1'b0;
            host_rdata <= 32'd0;
            mailbox_rvalid <= 1'b0;
            mailbox_rdata <= 128'd0;
        end
        else begin
            if(host_rvalid && host_rready) begin
                host_rvalid <= 1'b0;
            end
            if(mailbox_rvalid && mailbox_rready) begin
                mailbox_rvalid <= 1'b0;
            end

            if(op_wr) begin
                for(b = 0; b < 16; b = b + 1) begin
                    if(op_wstrb[b]) begin
                        mem[op_addr][b*8 +: 8] <= op_wdata[b*8 +: 8];
                    end
                end
            end
            else if(op_rd) begin
                if(op_is_host) begin
                    host_rdata <= mem[op_addr][op_lane*32 +: 32];
                    host_rvalid <= 1'b1;
                end
                else begin
                    mailbox_rdata <= mem[op_addr];
                    mailbox_rvalid <= 1'b1;
                end
            end
        end
    end
endmodule
