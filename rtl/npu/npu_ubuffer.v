`timescale 1ns / 1ps

module npu_ubuffer(
    input clk, rst,
    // npu_ubus slave port
    input [18:0] ub_addr,
    input ub_we,
    input [15:0] ub_wstrb,
    input [127:0] ub_wdata,
    input ub_req_valid,
    input ub_rready,
    output reg ub_req_ready,
    output reg ub_rvalid,
    output reg [127:0] ub_rdata
    );

    // 512KB unified buffer: 32768 words x 128 bit (16 bytes/word)
    // 512KB uses 128 RAMB36E1 on xc7z020 (140 available).
    (*ramstyle = "block"*) reg [127:0] mem [0:32767];
    integer b;

    always @(*) begin
        if(rst) begin
            ub_req_ready = 1'b0;
        end
        else begin
            ub_req_ready = (!ub_rvalid) || ub_rready;
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            ub_rvalid <= 1'b0;
            ub_rdata <= 128'd0;
        end
        else begin
            if(ub_rvalid && ub_rready) begin
                ub_rvalid <= 1'b0;
            end
            if(ub_req_valid && ub_req_ready) begin
                if(ub_we) begin
                    for(b = 0; b < 16; b = b + 1) begin
                        if(ub_wstrb[b]) begin
                            mem[ub_addr[18:4]][b*8 +: 8] <= ub_wdata[b*8 +: 8];
                        end
                    end
                end
                else begin
                    ub_rdata <= mem[ub_addr[18:4]];
                    ub_rvalid <= 1'b1;
                end
            end
        end
    end
endmodule
