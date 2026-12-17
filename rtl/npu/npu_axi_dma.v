`timescale 1ns / 1ps

module npu_axi_dma(
    input clk, rst,
    // ==================== npu_fabric slave: scheduler CSR port ====================
    input bus_req_valid,
    input bus_rready,
    input bus_we,
    input [11:0] bus_addr,
    input [15:0] bus_wstrb,
    input [127:0] bus_wdata,
    output reg bus_req_ready,
    output reg bus_rvalid,
    output reg [127:0] bus_rdata,
    // ==================== UB master port (128-bit, 16-byte words) ====================
    output reg ub_req_valid,
    output reg ub_we,
    output reg [18:0] ub_addr,
    output reg [15:0] ub_wstrb,
    output reg [127:0] ub_wdata,
    output reg ub_rready,
    input ub_req_ready,
    input ub_rvalid,
    input [127:0] ub_rdata,
    // ==================== AXI3 master: HP0-HP3 (64-bit, 6-bit ID) ====================
    output reg [5:0] awid,
    output reg [31:0] awaddr,
    output reg [3:0] awlen,
    output reg [2:0] awsize,
    output reg [1:0] awburst,
    output reg [1:0] awlock,
    output reg [3:0] awcache,
    output reg [2:0] awprot,
    output reg awvalid,
    input awready,
    output reg [5:0] wid,
    output reg [63:0] wdata,
    output reg [7:0] wstrb,
    output reg wlast,
    output reg wvalid,
    input wready,
    input [5:0] bid,
    input [1:0] bresp,
    input bvalid,
    output reg bready,
    output reg [5:0] arid,
    output reg [31:0] araddr,
    output reg [3:0] arlen,
    output reg [2:0] arsize,
    output reg [1:0] arburst,
    output reg [1:0] arlock,
    output reg [3:0] arcache,
    output reg [2:0] arprot,
    output reg arvalid,
    input arready,
    input [5:0] rid,
    input [63:0] rdata,
    input [1:0] rresp,
    input rlast,
    input rvalid,
    output reg rready,
    // ==================== event to scheduler ====================
    output reg irq
    );

    localparam CSR_CTRL   = 12'd0;
    localparam CSR_STATUS = 12'd4;
    localparam CSR_SRC    = 12'd8;
    localparam CSR_DST    = 12'd12;
    localparam CSR_LEN    = 12'd16;
    localparam CSR_MODE   = 12'd20;

    localparam ST_IDLE       = 4'd0;
    localparam ST_D2U_AR     = 4'd1;
    localparam ST_D2U_RDATA  = 4'd2;
    localparam ST_D2U_UWR    = 4'd3;
    localparam ST_U2D_AW     = 4'd4;
    localparam ST_U2D_UBREQ  = 4'd5;
    localparam ST_U2D_UBWAIT = 4'd6;
    localparam ST_U2D_WDATA  = 4'd7;
    localparam ST_U2D_BRESP  = 4'd8;

    reg [3:0] state;
    reg busy;
    reg done_sticky;
    reg error_sticky;

    reg [31:0] cfg_src;
    reg [31:0] cfg_dst;
    reg [31:0] cfg_len;
    reg [1:0] cfg_mode;

    reg [31:0] act_ddr_addr;
    reg [18:0] act_ub_addr;
    reg [31:0] words_rem;
    reg [3:0] burst_words_left;
    reg beat_phase;
    reg have_lo;
    reg [63:0] lo_buf;
    reg [127:0] w128_buf;
    reg [127:0] wdata_buf;
    reg [18:0] waddr_buf;
    reg err_pending;

    reg [8:0] bound_words;
    reg [3:0] chunk_words_c;
    reg [4:0] chunk_beats_c;
    reg [4:0] chunk_beats_m1_c;
    reg [31:0] csr_rdata;
    reg csr_wr;
    reg ctrl_start;
    reg ctrl_clear;

    always @(*) begin
        csr_wr = bus_req_valid && bus_req_ready && bus_we;
        ctrl_start = csr_wr && (bus_addr == CSR_CTRL) && bus_wstrb[0] && bus_wdata[0];
        ctrl_clear = csr_wr && (bus_addr == CSR_CTRL) && bus_wstrb[0] && bus_wdata[1];

        bound_words = (13'd4096 - {1'b0, act_ddr_addr[11:0]}) >> 4;
        if(words_rem < 32'd8) begin
            chunk_words_c = words_rem[3:0];
        end
        else begin
            chunk_words_c = 4'd8;
        end
        if(bound_words < {5'd0, chunk_words_c}) begin
            chunk_words_c = bound_words[3:0];
        end
        chunk_beats_c = {chunk_words_c, 1'b0};
        chunk_beats_m1_c = chunk_beats_c - 5'd1;

        csr_rdata = 32'd0;
        if(bus_addr == CSR_STATUS) begin
            csr_rdata = {29'd0, error_sticky, done_sticky, busy};
        end
        else if(bus_addr == CSR_SRC) begin
            csr_rdata = cfg_src;
        end
        else if(bus_addr == CSR_DST) begin
            csr_rdata = cfg_dst;
        end
        else if(bus_addr == CSR_LEN) begin
            csr_rdata = cfg_len;
        end
        else if(bus_addr == CSR_MODE) begin
            csr_rdata = {30'd0, cfg_mode};
        end
    end

    always @(*) begin
        bus_req_ready = 1'b0;
        if(!rst) begin
            bus_req_ready = (!bus_rvalid) || bus_rready;
        end
    end

    // ==================== bus read response ====================
    always @(posedge clk) begin
        if(rst) begin
            bus_rvalid <= 1'b0;
            bus_rdata <= 128'd0;
        end
        else begin
            if(bus_rvalid && bus_rready) begin
                bus_rvalid <= 1'b0;
            end
            if(bus_req_valid && bus_req_ready && !bus_we) begin
                bus_rdata <= {96'd0, csr_rdata};
                bus_rvalid <= 1'b1;
            end
        end
    end

    // ==================== AXI3 / UB output decode ====================
    always @(*) begin
        ub_req_valid = 1'b0;
        ub_we = 1'b0;
        ub_addr = 19'd0;
        ub_wstrb = 16'd0;
        ub_wdata = 128'd0;
        ub_rready = 1'b0;

        awid = 6'd0;
        awaddr = act_ddr_addr;
        awlen = 4'd0;
        awsize = 3'd3;
        awburst = 2'b01;
        awlock = 2'd0;
        awcache = 4'd0;
        awprot = 3'd0;
        awvalid = 1'b0;

        wid = 6'd0;
        wdata = 64'd0;
        wstrb = 8'd255;
        wlast = 1'b0;
        wvalid = 1'b0;

        bready = 1'b0;

        arid = 6'd0;
        araddr = act_ddr_addr;
        arlen = 4'd0;
        arsize = 3'd3;
        arburst = 2'b01;
        arlock = 2'd0;
        arcache = 4'd0;
        arprot = 3'd0;
        arvalid = 1'b0;

        rready = 1'b0;

        irq = done_sticky;

        case(state)
            ST_D2U_AR: begin
                arvalid = 1'b1;
                araddr = act_ddr_addr;
                arlen = chunk_beats_m1_c[3:0];
            end
            ST_D2U_RDATA: begin
                rready = 1'b1;
            end
            ST_D2U_UWR: begin
                ub_req_valid = 1'b1;
                ub_we = 1'b1;
                ub_addr = waddr_buf;
                ub_wstrb = 16'b1111111111111111;
                ub_wdata = wdata_buf;
            end
            ST_U2D_AW: begin
                awvalid = 1'b1;
                awaddr = act_ddr_addr;
                awlen = chunk_beats_m1_c[3:0];
            end
            ST_U2D_UBREQ: begin
                ub_req_valid = 1'b1;
                ub_we = 1'b0;
                ub_addr = act_ub_addr;
                ub_wstrb = 16'd0;
                ub_wdata = 128'd0;
            end
            ST_U2D_UBWAIT: begin
                ub_rready = 1'b1;
            end
            ST_U2D_WDATA: begin
                wvalid = 1'b1;
                if(beat_phase == 1'b0) begin
                    wdata = w128_buf[63:0];
                end
                else begin
                    wdata = w128_buf[127:64];
                end
                wstrb = 8'd255;
                wlast = beat_phase && (burst_words_left == 4'd1);
            end
            ST_U2D_BRESP: begin
                bready = 1'b1;
            end
            default: begin
            end
        endcase
    end

    // ==================== main control / datapath FSM ====================
    always @(posedge clk) begin
        if(rst) begin
            state <= ST_IDLE;
            busy <= 1'b0;
            done_sticky <= 1'b0;
            error_sticky <= 1'b0;
            cfg_src <= 32'd0;
            cfg_dst <= 32'd0;
            cfg_len <= 32'd0;
            cfg_mode <= 2'd0;
            act_ddr_addr <= 32'd0;
            act_ub_addr <= 19'd0;
            words_rem <= 32'd0;
            burst_words_left <= 4'd0;
            beat_phase <= 1'b0;
            have_lo <= 1'b0;
            lo_buf <= 64'd0;
            w128_buf <= 128'd0;
            wdata_buf <= 128'd0;
            waddr_buf <= 19'd0;
            err_pending <= 1'b0;
        end
        else begin
            // CSR configuration writes.
            if(csr_wr) begin
                if(bus_addr == CSR_SRC) begin
                    cfg_src <= bus_wdata[31:0];
                end
                else if(bus_addr == CSR_DST) begin
                    cfg_dst <= bus_wdata[31:0];
                end
                else if(bus_addr == CSR_LEN) begin
                    cfg_len <= bus_wdata[31:0];
                end
                else if(bus_addr == CSR_MODE) begin
                    cfg_mode <= bus_wdata[1:0];
                end
            end

            if(ctrl_clear) begin
                done_sticky <= 1'b0;
                error_sticky <= 1'b0;
            end

            // Start a new transfer only while idle.
            if(ctrl_start && !busy) begin
                if((cfg_len[3:0] == 4'd0) && (cfg_len[31:4] != 28'd0) &&
                   (cfg_src[3:0] == 4'd0) && (cfg_dst[3:0] == 4'd0) &&
                   (cfg_mode[1] == 1'b0)) begin
                    busy <= 1'b1;
                    done_sticky <= 1'b0;
                    error_sticky <= 1'b0;
                    err_pending <= 1'b0;
                    words_rem <= cfg_len[31:4];
                    if(cfg_mode[0] == 1'b0) begin
                        act_ddr_addr <= cfg_src;
                        act_ub_addr <= cfg_dst[18:0];
                        state <= ST_D2U_AR;
                    end
                    else begin
                        act_ub_addr <= cfg_src[18:0];
                        act_ddr_addr <= cfg_dst;
                        state <= ST_U2D_AW;
                    end
                end
                else begin
                    busy <= 1'b0;
                    done_sticky <= 1'b1;
                    error_sticky <= 1'b1;
                end
            end

            // Data movement engine.
            case(state)
                ST_IDLE: begin
                end
                ST_D2U_AR: begin
                    if(arready) begin
                        burst_words_left <= chunk_words_c;
                        have_lo <= 1'b0;
                        state <= ST_D2U_RDATA;
                    end
                end
                ST_D2U_RDATA: begin
                    if(rvalid) begin
                        if(rresp != 2'b00) begin
                            err_pending <= 1'b1;
                        end
                        if(have_lo == 1'b0) begin
                            lo_buf <= rdata;
                            have_lo <= 1'b1;
                        end
                        else begin
                            wdata_buf <= {rdata, lo_buf};
                            waddr_buf <= act_ub_addr;
                            have_lo <= 1'b0;
                            state <= ST_D2U_UWR;
                        end
                    end
                end
                ST_D2U_UWR: begin
                    if(ub_req_ready) begin
                        act_ub_addr <= act_ub_addr + 19'd16;
                        act_ddr_addr <= act_ddr_addr + 32'd16;
                        words_rem <= words_rem - 32'd1;
                        if(burst_words_left == 4'd1) begin
                            burst_words_left <= 4'd0;
                            if(words_rem == 32'd1) begin
                                busy <= 1'b0;
                                done_sticky <= 1'b1;
                                error_sticky <= err_pending;
                                state <= ST_IDLE;
                            end
                            else begin
                                state <= ST_D2U_AR;
                            end
                        end
                        else begin
                            burst_words_left <= burst_words_left - 4'd1;
                            state <= ST_D2U_RDATA;
                        end
                    end
                end
                ST_U2D_AW: begin
                    if(awready) begin
                        burst_words_left <= chunk_words_c;
                        beat_phase <= 1'b0;
                        state <= ST_U2D_UBREQ;
                    end
                end
                ST_U2D_UBREQ: begin
                    if(ub_req_ready) begin
                        state <= ST_U2D_UBWAIT;
                    end
                end
                ST_U2D_UBWAIT: begin
                    if(ub_rvalid) begin
                        w128_buf <= ub_rdata;
                        beat_phase <= 1'b0;
                        state <= ST_U2D_WDATA;
                    end
                end
                ST_U2D_WDATA: begin
                    if(wready) begin
                        if(beat_phase == 1'b0) begin
                            beat_phase <= 1'b1;
                        end
                        else begin
                            beat_phase <= 1'b0;
                            act_ub_addr <= act_ub_addr + 19'd16;
                            act_ddr_addr <= act_ddr_addr + 32'd16;
                            words_rem <= words_rem - 32'd1;
                            if(burst_words_left == 4'd1) begin
                                burst_words_left <= 4'd0;
                                state <= ST_U2D_BRESP;
                            end
                            else begin
                                burst_words_left <= burst_words_left - 4'd1;
                                state <= ST_U2D_UBREQ;
                            end
                        end
                    end
                end
                ST_U2D_BRESP: begin
                    if(bvalid) begin
                        if(bresp != 2'b00) begin
                            err_pending <= 1'b1;
                        end
                        if(words_rem == 32'd0) begin
                            busy <= 1'b0;
                            done_sticky <= 1'b1;
                            error_sticky <= err_pending | (bresp != 2'b00);
                            state <= ST_IDLE;
                        end
                        else begin
                            state <= ST_U2D_AW;
                        end
                    end
                end
                default: begin
                    state <= ST_IDLE;
                    busy <= 1'b0;
                end
            endcase
        end
    end
endmodule
