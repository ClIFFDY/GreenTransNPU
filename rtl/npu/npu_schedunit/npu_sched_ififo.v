`timescale 1ns / 1ps

module npu_sched_ififo(
    input clk, rst,
    // ==================== upstream: 32-bit half write from axi_bus_port ====================
    input wr_valid,
    input wr_half,
    input [31:0] wr_wdata,
    input flush,
    output reg wr_ready,
    // ==================== downstream: 64-bit instruction to decoder ====================
    input pop,
    output reg [63:0] rdata,
    output reg empty,
    output reg full,
    output reg [3:0] count
    );

    localparam FIFO_DEPTH = 4'd8;

    reg [63:0] mem [0:7];
    reg [2:0] wptr;
    reg [2:0] rptr;
    reg [3:0] fifo_count;
    reg [31:0] lo_data;
    reg [31:0] hi_data;
    reg lo_valid;
    reg hi_valid;
    reg push_do;

    always @(*) begin
        if(rst) begin
            wr_ready = 1'b0;
            rdata = 64'd0;
            empty = 1'b1;
            full = 1'b0;
            count = 4'd0;
        end
        else begin
            wr_ready = (fifo_count != FIFO_DEPTH);
            rdata = mem[rptr];
            empty = (fifo_count == 4'd0);
            full = (fifo_count == FIFO_DEPTH);
            count = fifo_count;
        end
        push_do = 1'b0;
        if(!rst && wr_valid && wr_ready) begin
            if(wr_half == 1'b0 && hi_valid) begin
                push_do = 1'b1;
            end
            else if(wr_half == 1'b1 && lo_valid) begin
                push_do = 1'b1;
            end
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            wptr <= 3'd0;
            rptr <= 3'd0;
            fifo_count <= 4'd0;
            lo_data <= 32'd0;
            hi_data <= 32'd0;
            lo_valid <= 1'b0;
            hi_valid <= 1'b0;
        end
        else if(flush) begin
            wptr <= 3'd0;
            rptr <= 3'd0;
            fifo_count <= 4'd0;
            lo_valid <= 1'b0;
            hi_valid <= 1'b0;
        end
        else begin
            if(wr_valid && wr_ready) begin
                if(wr_half == 1'b0) begin
                    if(hi_valid) begin
                        hi_valid <= 1'b0;
                    end
                    else begin
                        lo_data <= wr_wdata;
                        lo_valid <= 1'b1;
                    end
                end
                else begin
                    if(lo_valid) begin
                        lo_valid <= 1'b0;
                    end
                    else begin
                        hi_data <= wr_wdata;
                        hi_valid <= 1'b1;
                    end
                end
            end

            if(push_do) begin
                if(wr_half == 1'b0) begin
                    mem[wptr] <= {hi_data, wr_wdata};
                end
                else begin
                    mem[wptr] <= {wr_wdata, lo_data};
                end
                wptr <= wptr + 3'd1;
            end

            if(pop && !empty) begin
                rptr <= rptr + 3'd1;
            end

            if(push_do && !(pop && !empty)) begin
                fifo_count <= fifo_count + 4'd1;
            end
            else if(!push_do && (pop && !empty)) begin
                fifo_count <= fifo_count - 4'd1;
            end
        end
    end
endmodule
