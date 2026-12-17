`timescale 1ns / 1ps

module npu_schedunit_top(
    input clk, rst,
    // ==================== upstream: unified schedunit bus slave port ====================
    input bus_req_valid,
    input bus_we,
    input [11:0] bus_addr,
    input [3:0] bus_wstrb,
    input [31:0] bus_wdata,
    input bus_rready,
    output reg bus_req_ready,
    output reg bus_rvalid,
    output reg [31:0] bus_rdata,
    // ==================== event inputs ====================
    input [15:0] evt,
    // ==================== downstream: npu_fabric master port ====================
    input m_req_ready,
    input m_rvalid,
    input [127:0] m_rdata,
    output m_req_valid,
    output m_we,
    output [19:0] m_addr,
    output [15:0] m_wstrb,
    output [127:0] m_wdata,
    output m_rready
    );

    // Host program/CSR window:
    //   0x000..0x7FF : instruction RAM write (index=addr[10:3], half=addr[2])
    //   0x800        : CTRL       (bit0 start, bit1 clear done)
    //   0x804        : STATUS     (bit0 done sticky, bit1 busy)
    //   0x808        : PACK_STRIDE[15:0]
    //   0x80C        : START_PC[7:0]
    localparam OP_DMA128 = 5'd1;
    localparam OP_DMA32 = 5'd2;
    localparam OP_REG_W = 5'd3;
    localparam OP_PACK4 = 5'd6;
    localparam CSR_CTRL = 12'd2048;
    localparam CSR_STATUS = 12'd2052;
    localparam CSR_PACK_STRIDE = 12'd2056;
    localparam CSR_START_PC = 12'd2060;
    localparam CSR_OUT_STRIDE = 12'd2064;

    reg [7:0] start_pc_r;
    reg [15:0] pack_stride_r;
    reg [15:0] out_stride_r;
    reg running;
    reg done_sticky;
    reg dma_busy;
    reg start_wr;
    reg wait_hit;
    reg dma_fire;
    reg stop_invalid;
    reg hold_pc;
    reg dec_hold;
    reg flush_dec;
    reg uop_valid;
    reg [2:0] uop_op;
    reg [2:0] uop_mode;
    reg [19:0] uop_src;
    reg [19:0] uop_dst;
    reg [12:0] uop_len;
    reg [31:0] uop_imm;

    wire [7:0] pc;
    wire [63:0] instr;
    wire fetch_stop;
    wire dec_valid;
    wire dec_we;
    wire dec_is_dma;
    wire dec_is_wait;
    wire dec_is_end;
    wire [4:0] dec_op;
    wire [7:0] dec_pc;
    wire [2:0] dec_mode;
    wire [6:0] dec_aux;
    wire [17:0] dec_src;
    wire [17:0] dec_dst;
    wire [12:0] dec_len;
    wire [31:0] dec_imm;
    wire [2:0] dec_rs1;
    wire [2:0] dec_rs2;
    wire [2:0] dec_rs3;
    wire [2:0] dec_rd;
    wire [31:0] rd0_data;
    wire [31:0] rd1_data;
    wire [31:0] rd2_data;
    wire [31:0] alu_result;
    wire [7:0] alu_next_pc;
    wire alu_redirect;
    wire dma_uop_ready;
    wire dma_uop_done;

    always @(*) begin
        bus_req_ready = 1'b0;
        if(!rst) begin
            bus_req_ready = (!bus_rvalid) || bus_rready;
        end
        start_wr = bus_req_valid && bus_req_ready && bus_we &&
                   (bus_addr == CSR_CTRL) && bus_wstrb[0] && bus_wdata[0];

        uop_valid = 1'b0;
        uop_op = 3'd0;
        uop_mode = 3'd0;
        uop_src = 20'd0;
        uop_dst = 20'd0;
        uop_len = 13'd0;
        uop_imm = 32'd0;
        if(dec_op == OP_DMA128) begin
            uop_op = 3'd1;
            uop_mode = dec_mode;
            if(dec_aux[0]) uop_src = rd0_data[19:0]; else uop_src = {2'b00, dec_src};
            if(dec_aux[1]) uop_dst = rd1_data[19:0]; else uop_dst = {2'b00, dec_dst};
            if(dec_aux[2]) uop_len = rd2_data[12:0]; else uop_len = dec_len;
        end
        else if(dec_op == OP_DMA32) begin
            uop_op = 3'd2;
            uop_mode = dec_mode;
            if(dec_aux[0]) uop_src = rd0_data[19:0]; else uop_src = {2'b00, dec_src};
            if(dec_aux[1]) uop_dst = rd1_data[19:0]; else uop_dst = {2'b00, dec_dst};
            if(dec_aux[2]) uop_len = rd2_data[12:0]; else uop_len = dec_len;
        end
        else if(dec_op == OP_PACK4) begin
            uop_op = 3'd4;
            uop_mode = dec_mode;
            if(dec_aux[0]) uop_src = rd0_data[19:0]; else uop_src = {2'b00, dec_src};
            if(dec_aux[1]) uop_dst = rd1_data[19:0]; else uop_dst = {2'b00, dec_dst};
            if(dec_aux[2]) uop_len = rd2_data[12:0]; else uop_len = dec_len;
        end
        else if(dec_op == OP_REG_W) begin
            uop_op = 3'd3;
            uop_mode = dec_mode;
            uop_src = 20'd0;
            if(dec_aux[1]) uop_dst = rd1_data[19:0]; else uop_dst = {2'b00, dec_dst};
            uop_len = 13'd0;
            if(dec_aux[0]) uop_imm = rd0_data; else uop_imm = dec_imm;
        end
        uop_valid = dec_is_dma && (!dma_busy) && (!start_wr) && running;

        wait_hit = dec_is_wait && ((evt & dec_imm[15:0]) != 16'd0);
        dma_fire = uop_valid && dma_uop_ready;
        flush_dec = start_wr || alu_redirect || dec_is_end ||
                    wait_hit || dma_fire || dma_busy;
        dec_hold = (dec_is_wait && (!wait_hit)) ||
                   (dec_is_dma && (!dma_uop_ready) && (!dma_busy)) ||
                   ((!running) && (!start_wr));
        hold_pc = dma_busy || dec_is_dma || dec_is_wait || dec_is_end ||
                  ((!running) && (!start_wr)) ||
                  (fetch_stop && (!alu_redirect) && (!dec_is_dma) &&
                   (!dec_is_wait) && (!dec_is_end) && (!dma_busy));
        stop_invalid = fetch_stop && (!alu_redirect) && (!dec_is_dma) &&
                       (!dec_is_wait) && (!dec_is_end) && (!dma_busy) && running;
    end

    always @(posedge clk) begin
        if(rst) begin
            bus_rvalid <= 1'b0;
            bus_rdata <= 32'd0;
            start_pc_r <= 8'd0;
            pack_stride_r <= 16'd0;
            out_stride_r <= 16'd0;
            running <= 1'b0;
            done_sticky <= 1'b0;
            dma_busy <= 1'b0;
        end
        else begin
            if(start_wr) begin
                running <= 1'b1;
                dma_busy <= 1'b0;
                done_sticky <= 1'b0;
            end
            if(dec_is_end && running) begin
                running <= 1'b0;
                done_sticky <= 1'b1;
            end
            if(stop_invalid) begin
                running <= 1'b0;
                done_sticky <= 1'b1;
            end
            if(bus_req_valid && bus_req_ready && bus_we &&
               (bus_addr == CSR_CTRL) && bus_wstrb[0] && bus_wdata[1]) begin
                done_sticky <= 1'b0;
            end
            if(dma_fire) begin
                dma_busy <= 1'b1;
            end
            else if(dma_busy && dma_uop_done) begin
                dma_busy <= 1'b0;
            end
            if(bus_req_valid && bus_req_ready && bus_we &&
               (bus_addr == CSR_START_PC) && bus_wstrb[0]) begin
                start_pc_r <= bus_wdata[7:0];
            end
            if(bus_req_valid && bus_req_ready && bus_we &&
               (bus_addr == CSR_PACK_STRIDE)) begin
                if(bus_wstrb[0]) begin
                    pack_stride_r[7:0] <= bus_wdata[7:0];
                end
                if(bus_wstrb[1]) begin
                    pack_stride_r[15:8] <= bus_wdata[15:8];
                end
            end
            if(bus_req_valid && bus_req_ready && bus_we &&
               (bus_addr == CSR_OUT_STRIDE)) begin
                if(bus_wstrb[0]) begin
                    out_stride_r[7:0] <= bus_wdata[7:0];
                end
                if(bus_wstrb[1]) begin
                    out_stride_r[15:8] <= bus_wdata[15:8];
                end
            end

            if(bus_rvalid && bus_rready) begin
                bus_rvalid <= 1'b0;
            end
            if(bus_req_valid && bus_req_ready && !bus_we) begin
                if(bus_addr == CSR_STATUS) begin
                    bus_rdata <= {30'd0, running, done_sticky};
                end
                else if(bus_addr == CSR_PACK_STRIDE) begin
                    bus_rdata <= {16'd0, pack_stride_r};
                end
                else if(bus_addr == CSR_OUT_STRIDE) begin
                    bus_rdata <= {16'd0, out_stride_r};
                end
                else if(bus_addr == CSR_START_PC) begin
                    bus_rdata <= {24'd0, start_pc_r};
                end
                else begin
                    bus_rdata <= 32'd0;
                end
                bus_rvalid <= 1'b1;
            end
        end
    end

    npu_sched_pc u_pc(
        .clk(clk),
        .rst(rst),
        .load(start_wr),
        .load_pc(start_pc_r),
        .next_pc(alu_next_pc),
        .pc(pc)
        );

    npu_sched_imem u_imem(
        .clk(clk),
        .rst(rst),
        .bus_req_valid(bus_req_valid),
        .bus_req_ready(bus_req_ready),
        .bus_we(bus_we),
        .bus_addr(bus_addr),
        .bus_wstrb(bus_wstrb),
        .bus_wdata(bus_wdata),
        .pc_addr(pc),
        .inst_out(instr)
        );

    npu_sched_cpu_decoder u_decoder(
        .clk(clk),
        .rst(rst),
        .instr(instr),
        .fetch_pc(pc),
        .flush(flush_dec),
        .hold(dec_hold),
        .fetch_stop(fetch_stop),
        .dec_valid(dec_valid),
        .dec_op(dec_op),
        .dec_pc(dec_pc),
        .dec_mode(dec_mode),
        .dec_aux(dec_aux),
        .dec_src(dec_src),
        .dec_dst(dec_dst),
        .dec_len(dec_len),
        .dec_imm(dec_imm),
        .dec_rs1(dec_rs1),
        .dec_rs2(dec_rs2),
        .dec_rs3(dec_rs3),
        .dec_rd(dec_rd),
        .dec_we(dec_we),
        .dec_is_dma(dec_is_dma),
        .dec_is_wait(dec_is_wait),
        .dec_is_end(dec_is_end)
        );

    npu_sched_regfile u_regfile(
        .clk(clk),
        .rst(rst),
        .we(dec_we),
        .waddr(dec_rd),
        .wdata(alu_result),
        .rd0_addr(dec_rs1),
        .rd1_addr(dec_rs2),
        .rd2_addr(dec_rs3),
        .rd0_data(rd0_data),
        .rd1_data(rd1_data),
        .rd2_data(rd2_data)
        );

    npu_sched_alu u_alu(
        .op(dec_op),
        .rs1_val(rd0_data),
        .rs2_val(rd1_data),
        .imm(dec_imm),
        .dec_pc(dec_pc),
        .live_pc(pc),
        .hold_pc(hold_pc),
        .result(alu_result),
        .next_pc(alu_next_pc),
        .redirect(alu_redirect)
        );

    npu_sched_dma u_dma(
        .clk(clk),
        .rst(rst),
        .uop_valid(uop_valid),
        .uop_op(uop_op),
        .uop_mode(uop_mode),
        .uop_src(uop_src),
        .uop_dst(uop_dst),
        .uop_len(uop_len),
        .uop_imm(uop_imm),
        .pack_stride(pack_stride_r),
        .out_stride(out_stride_r),
        .uop_ready(dma_uop_ready),
        .uop_done(dma_uop_done),
        .m_req_ready(m_req_ready),
        .m_rvalid(m_rvalid),
        .m_rdata(m_rdata),
        .m_req_valid(m_req_valid),
        .m_we(m_we),
        .m_addr(m_addr),
        .m_wstrb(m_wstrb),
        .m_wdata(m_wdata),
        .m_rready(m_rready)
        );
endmodule
