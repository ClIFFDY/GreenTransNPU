`timescale 1ns / 1ps

// Posted-write picorv32 memory interface to AXI3 full master bridge.
// CPU stores are accepted immediately into a 32-entry write-combining FIFO
// and drained as AXI3 INCR bursts (up to 16 beats). CPU reads flush the
// FIFO and then issue a single-beat AXI3 read.
module picorv32_axi3_bridge(
    input clk,
    input resetn,
    // ==================== CPU memory interface ====================
    input cpu_valid,
    input [31:0] cpu_addr,
    input [31:0] cpu_wdata,
    input [3:0] cpu_wstrb,
    output reg cpu_ready,
    output reg [31:0] cpu_rdata,
    // ==================== AXI3 master: write address ====================
    output reg [11:0] awid,
    output reg [31:0] awaddr,
    output reg [3:0] awlen,
    output reg [2:0] awsize,
    output reg [1:0] awburst,
    output reg [1:0] awlock,
    output reg [3:0] awcache,
    output reg [2:0] awprot,
    output reg awvalid,
    input awready,
    // ==================== AXI3 master: write data ====================
    output reg [11:0] wid,
    output reg [31:0] wdata,
    output reg [3:0] wstrb,
    output reg wlast,
    output reg wvalid,
    input wready,
    // ==================== AXI3 master: write response ====================
    input [11:0] bid,
    input [1:0] bresp,
    input bvalid,
    output reg bready,
    // ==================== AXI3 master: read address ====================
    output reg [11:0] arid,
    output reg [31:0] araddr,
    output reg [3:0] arlen,
    output reg [2:0] arsize,
    output reg [1:0] arburst,
    output reg [1:0] arlock,
    output reg [3:0] arcache,
    output reg [2:0] arprot,
    output reg arvalid,
    input arready,
    // ==================== AXI3 master: read data ====================
    input [11:0] rid,
    input [31:0] rdata,
    input [1:0] rresp,
    input rlast,
    input rvalid,
    output reg rready
    );

    localparam FIFO_DEPTH = 32;
    localparam W_IDLE = 2'd0;
    localparam W_AW   = 2'd1;
    localparam W_DATA = 2'd2;
    localparam W_B    = 2'd3;
    localparam R_IDLE  = 3'd0;
    localparam R_FLUSH = 3'd1;
    localparam R_AR    = 3'd2;
    localparam R_R     = 3'd3;
    localparam R_DONE  = 3'd4;

    reg [12:0] f_addr [0:FIFO_DEPTH-1];
    reg [31:0] f_data [0:FIFO_DEPTH-1];
    reg [3:0] f_strb [0:FIFO_DEPTH-1];
    reg f_end [0:FIFO_DEPTH-1];
    reg [4:0] wr_ptr;
    reg [4:0] rd_ptr;
    reg [5:0] f_count;
    reg [4:0] tail_seglen;

    reg [1:0] w_state;
    reg [2:0] r_state;
    reg [31:0] awaddr_r;
    reg [3:0] awlen_r;
    reg [4:0] w_rem;
    reg [12:0] r_addr_lat;
    reg [31:0] r_data_lat;
    reg [5:0] idle_cnt;

    reg push;
    reg pop;
    reg merge;
    reg [4:0] prev_idx;
    reg force_flush;
    reg [5:0] head_len;
    reg head_closed;
    reg [4:0] scan_idx;
    integer si;

    always @(*) begin
        prev_idx = wr_ptr - 5'd1;
        merge = 1'b0;
        if((f_count != 6'd0) && (r_state == R_IDLE) &&
           !(pop && (f_count == 6'd1))) begin
            if(!f_end[prev_idx] &&
               (cpu_addr[12:0] == (f_addr[prev_idx] + 13'd4)) &&
               (f_addr[prev_idx][11:0] <= 12'hFF8)) begin
                merge = 1'b1;
            end
        end

        head_len = 6'd0;
        head_closed = 1'b0;
        scan_idx = 5'd0;
        for(si = 0; si < FIFO_DEPTH; si = si + 1) begin
            if((si < f_count) && !head_closed) begin
                scan_idx = rd_ptr + si[4:0];
                head_len = head_len + 6'd1;
                if(f_end[scan_idx]) begin
                    head_closed = 1'b1;
                end
            end
        end

        force_flush = (r_state == R_FLUSH) || (idle_cnt >= 6'd63);

        cpu_ready = 1'b0;
        cpu_rdata = r_data_lat;
        if(cpu_wstrb != 4'd0) begin
            if((r_state == R_IDLE) && (f_count < 6'd32)) begin
                cpu_ready = 1'b1;
            end
        end
        else begin
            if(r_state == R_DONE) begin
                cpu_ready = 1'b1;
            end
        end

        push = cpu_valid && (cpu_wstrb != 4'd0) && cpu_ready;
        pop = (w_state == W_DATA) && wready;

        awid = 12'd0;
        awaddr = awaddr_r;
        awlen = awlen_r;
        awsize = 3'd2;
        awburst = 2'b01;
        awlock = 2'd0;
        awcache = 4'd0;
        awprot = 3'd0;
        awvalid = 1'b0;

        wid = 12'd0;
        wdata = f_data[rd_ptr];
        wstrb = f_strb[rd_ptr];
        wlast = (w_rem == 5'd0);
        wvalid = 1'b0;

        bready = 1'b0;

        arid = 12'd0;
        araddr = {19'd0, r_addr_lat};
        arlen = 4'd0;
        arsize = 3'd2;
        arburst = 2'b01;
        arlock = 2'd0;
        arcache = 4'd0;
        arprot = 3'd0;
        arvalid = 1'b0;

        rready = 1'b0;

        case(w_state)
            W_AW: begin
                awvalid = 1'b1;
            end
            W_DATA: begin
                wvalid = 1'b1;
            end
            W_B: begin
                bready = 1'b1;
            end
            default: begin
            end
        endcase

        case(r_state)
            R_AR: begin
                arvalid = 1'b1;
            end
            R_R: begin
                rready = 1'b1;
            end
            default: begin
            end
        endcase
    end

    always @(posedge clk) begin
        if(!resetn) begin
            wr_ptr <= 5'd0;
            rd_ptr <= 5'd0;
            f_count <= 6'd0;
            tail_seglen <= 5'd0;
            w_state <= W_IDLE;
            r_state <= R_IDLE;
            awaddr_r <= 32'd0;
            awlen_r <= 4'd0;
            w_rem <= 5'd0;
            r_addr_lat <= 13'd0;
            r_data_lat <= 32'd0;
            idle_cnt <= 6'd0;
        end
        else begin
            // Write FIFO push/pop bookkeeping.
            if(push) begin
                f_addr[wr_ptr] <= cpu_addr[12:0];
                f_data[wr_ptr] <= cpu_wdata;
                f_strb[wr_ptr] <= cpu_wstrb;
                if(merge) begin
                    f_end[wr_ptr] <= (tail_seglen == 5'd15);
                    tail_seglen <= tail_seglen + 5'd1;
                end
                else begin
                    f_end[wr_ptr] <= 1'b0;
                    if(f_count != 6'd0) begin
                        f_end[prev_idx] <= 1'b1;
                    end
                    tail_seglen <= 5'd1;
                end
                wr_ptr <= wr_ptr + 5'd1;
            end
            if(pop) begin
                rd_ptr <= rd_ptr + 5'd1;
            end
            if(push && !pop) begin
                f_count <= f_count + 6'd1;
            end
            else if(!push && pop) begin
                f_count <= f_count - 6'd1;
            end

            // Idle timeout for partial bursts.
            if(push || (f_count == 6'd0) || (w_state != W_IDLE)) begin
                idle_cnt <= 6'd0;
            end
            else if(idle_cnt < 6'd63) begin
                idle_cnt <= idle_cnt + 6'd1;
            end

            // Write burst engine.
            case(w_state)
                W_IDLE: begin
                    if((f_count != 6'd0) && (head_closed || force_flush)) begin
                        awaddr_r <= {19'd0, f_addr[rd_ptr]};
                        awlen_r <= head_len[3:0] - 4'd1;
                        w_rem <= head_len[4:0] - 5'd1;
                        w_state <= W_AW;
                    end
                end
                W_AW: begin
                    if(awready) begin
                        w_state <= W_DATA;
                    end
                end
                W_DATA: begin
                    if(wready) begin
                        if(w_rem == 5'd0) begin
                            w_state <= W_B;
                        end
                        else begin
                            w_rem <= w_rem - 5'd1;
                        end
                    end
                end
                W_B: begin
                    if(bvalid) begin
                        w_state <= W_IDLE;
                    end
                end
                default: begin
                    w_state <= W_IDLE;
                end
            endcase

            // Read path.
            case(r_state)
                R_IDLE: begin
                    if(cpu_valid && (cpu_wstrb == 4'd0)) begin
                        r_addr_lat <= cpu_addr[12:0];
                        r_state <= R_FLUSH;
                    end
                end
                R_FLUSH: begin
                    if((f_count == 6'd0) && (w_state == W_IDLE)) begin
                        r_state <= R_AR;
                    end
                end
                R_AR: begin
                    if(arready) begin
                        r_state <= R_R;
                    end
                end
                R_R: begin
                    if(rvalid) begin
                        r_data_lat <= rdata;
                        r_state <= R_DONE;
                    end
                end
                R_DONE: begin
                    if(cpu_valid) begin
                        r_state <= R_IDLE;
                    end
                end
                default: begin
                    r_state <= R_IDLE;
                end
            endcase
        end
    end
endmodule
