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
    output m_rready,
    // ==================== interrupt to host CPU ====================
    output irq
    );

    // Host program/CSR window:
    //   0x000..0x7FF : instruction RAM write (index=addr[10:3], half=addr[2])
    //   0x800..0xFFF : scheduler CSR window (decoded in npu_sched_csr)
    localparam OP_DMA128 = 5'd1;
    localparam OP_DMA32 = 5'd2;
    localparam OP_REG_W = 5'd3;
    localparam OP_PACK4 = 5'd6;

    reg running;
    reg done_sticky;
    reg [1:0] cur_task;
    reg wait_hit;
    reg dma_fire;
    reg stop_invalid;
    reg hold_pc;
    reg dec_hold;
    reg flush_dec;
    reg uop_valid;
    reg uop_ch;
    reg [2:0] uop_op;
    reg [2:0] uop_mode;
    reg [19:0] uop_src;
    reg [19:0] uop_dst;
    reg [12:0] uop_len;
    reg [31:0] uop_imm;
    reg csr_host_we;
    reg csr_host_re;
    reg csr_core_valid;
    reg csr_core_rs1_nz;
    reg [31:0] csr_core_wdata;
    reg end_fire;
    reg [15:0] evt_all;
    reg yield_fire;
    reg dispatch_fire;
    reg wait_yield_hit;
    reg wait_yield_enter;
    reg task_end_fire;
    reg task_start_fire;
    reg task_switch_en;
    reg [1:0] dispatch_target;
    reg [1:0] switch_target;
    reg [9:0] switch_save_pc;
    reg [1:0] task_start_slot;
    reg [9:0] task_start_pc;
    reg [3:0] bank_clear;
    reg done_set;

    wire [9:0] pc;
    wire [63:0] instr;
    wire fetch_stop;
    wire dec_valid;
    wire dec_we;
    wire dec_is_dma;
    wire dec_is_wait;
    wire dec_is_end;
    wire dec_is_csr;
    wire dec_is_yield;
    wire dec_is_dispatch;
    wire dec_is_wait_yield;
    wire dec_is_task_end;
    wire dec_is_task_start;
    wire [4:0] dec_op;
    wire [9:0] dec_pc;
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
    wire [2:0] dec_csr_funct3;
    wire [11:0] dec_csr_addr;
    wire [4:0] dec_csr_zimm;
    wire dec_csr_imm;
    wire [31:0] rd0_data;
    wire [31:0] rd1_data;
    wire [31:0] rd2_data;
    wire [31:0] alu_result;
    wire [9:0] alu_next_pc;
    wire alu_redirect;
    wire dma_uop_ready;
    wire [1:0] dma_ch_done;
    wire [2:0] dma_ch0_cnt;
    wire [2:0] dma_ch1_cnt;
    wire dma_ch0_busy;
    wire dma_ch1_busy;
    wire dma_busy;
    wire [31:0] csr_host_rdata;
    wire [31:0] csr_core_rdata;
    wire [15:0] evt_pending_w;
    wire [3:0] task_ready_w;
    wire [3:0] task_free_w;
    wire [3:0] task_running_w;
    wire [3:0] task_waiting_w;
    wire start_wr;
    wire clear_done;
    wire [9:0] start_pc_r;
    wire [15:0] pack_stride_r;
    wire [15:0] out_stride_r;
    wire [1:0] imem_page;

    always @(*) begin
        bus_req_ready = 1'b0;
        if(!rst) begin
            bus_req_ready = (!bus_rvalid) || bus_rready;
        end
        csr_host_we = bus_req_valid && bus_req_ready && bus_we && bus_addr[11];
        csr_host_re = bus_req_valid && bus_req_ready && (!bus_we) && bus_addr[11];
        csr_core_valid = dec_is_csr && running && (!start_wr);
        if(dec_csr_imm) begin
            csr_core_rs1_nz = (dec_csr_zimm != 5'd0);
            csr_core_wdata = {27'd0, dec_csr_zimm};
        end
        else begin
            csr_core_rs1_nz = (dec_rs1 != 3'd0);
            csr_core_wdata = rd0_data;
        end

        uop_valid = 1'b0;
        uop_ch = dec_aux[3];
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
        evt_all = evt | {11'd0, dma_ch_done[1], dma_ch_done[0], 3'b000};

        dispatch_target = rd0_data[1:0];
        task_start_slot = rd0_data[1:0];
        task_start_pc = rd1_data[9:0];

        yield_fire = dec_is_yield && running && (!start_wr) &&
                     (cur_task != 2'd0);
        dispatch_fire = dec_is_dispatch && running && (!start_wr) &&
                        (dispatch_target != 2'd0) &&
                        (dispatch_target != cur_task);
        wait_yield_hit = dec_is_wait_yield && running && (!start_wr) &&
                         ((evt_pending_w & dec_imm[15:0]) != 16'd0);
        wait_yield_enter = dec_is_wait_yield && running && (!start_wr) &&
                           (cur_task != 2'd0) && (!wait_yield_hit);
        task_end_fire = dec_is_task_end && running && (!start_wr) &&
                        (cur_task != 2'd0);
        task_start_fire = dec_is_task_start && running && (!start_wr) &&
                          (task_start_slot != 2'd0) &&
                          (task_start_slot != cur_task);

        task_switch_en = 1'b0;
        switch_target = 2'd0;
        if(yield_fire) begin
            task_switch_en = 1'b1;
            switch_target = 2'd0;
        end
        else if(dispatch_fire) begin
            task_switch_en = 1'b1;
            switch_target = dispatch_target;
        end
        else if(wait_yield_enter) begin
            task_switch_en = 1'b1;
            switch_target = 2'd0;
        end
        else if(task_end_fire) begin
            task_switch_en = 1'b1;
            switch_target = 2'd0;
        end
        switch_save_pc = dec_pc + 10'd1;

        bank_clear = 4'b0000;
        if(task_start_fire) begin
            bank_clear[task_start_slot] = 1'b1;
        end

        uop_valid = dec_is_dma && (!start_wr) && running;
        dma_fire = uop_valid && dma_uop_ready;
        end_fire = dec_is_end && (!dma_busy);
        wait_hit = dec_is_wait && (!dma_busy) &&
                   ((evt_all & dec_imm[15:0]) != 16'd0);

        flush_dec = start_wr || alu_redirect || end_fire ||
                    wait_hit || task_switch_en;
        dec_hold = (dec_is_wait && (!wait_hit)) ||
                   (dec_is_dma && (!dma_uop_ready)) ||
                   (dec_is_end && dma_busy) ||
                   ((!running) && (!start_wr));
        hold_pc = (dec_is_dma && (!dma_fire)) ||
                  dec_is_wait || dec_is_end ||
                  ((!running) && (!start_wr)) ||
                  (fetch_stop && (!alu_redirect) && (!task_switch_en) &&
                   (!dec_is_dma) && (!dec_is_wait) && (!dec_is_end) &&
                   (!dma_busy));
        stop_invalid = fetch_stop && (!alu_redirect) && (!task_switch_en) &&
                       (!dec_is_dma) && (!dec_is_wait) && (!dec_is_end) &&
                       (!dma_busy) && running;
        done_set = (end_fire && running) || stop_invalid;
    end

    always @(posedge clk) begin
        if(rst) begin
            bus_rvalid <= 1'b0;
            bus_rdata <= 32'd0;
            running <= 1'b0;
            done_sticky <= 1'b0;
            cur_task <= 2'd0;
        end
        else begin
            if(start_wr) begin
                running <= 1'b1;
                done_sticky <= 1'b0;
                cur_task <= 2'd0;
            end
            else if(task_switch_en) begin
                cur_task <= switch_target;
            end
            if(end_fire && running) begin
                running <= 1'b0;
                done_sticky <= 1'b1;
            end
            if(stop_invalid) begin
                running <= 1'b0;
                done_sticky <= 1'b1;
            end
            if(clear_done) begin
                done_sticky <= 1'b0;
            end
            if(bus_rvalid && bus_rready) begin
                bus_rvalid <= 1'b0;
            end
            if(bus_req_valid && bus_req_ready && !bus_we) begin
                if(bus_addr[11]) begin
                    bus_rdata <= csr_host_rdata;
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
        .cur_task(cur_task),
        .load(start_wr),
        .load_pc(start_pc_r),
        .next_pc(alu_next_pc),
        .switch_en(task_switch_en),
        .switch_save_pc(switch_save_pc),
        .task_start_en(task_start_fire),
        .task_start_slot(task_start_slot),
        .task_start_pc(task_start_pc),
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
        .imem_page(imem_page),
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
        .dec_csr_funct3(dec_csr_funct3),
        .dec_csr_addr(dec_csr_addr),
        .dec_csr_zimm(dec_csr_zimm),
        .dec_csr_imm(dec_csr_imm),
        .dec_we(dec_we),
        .dec_is_dma(dec_is_dma),
        .dec_is_wait(dec_is_wait),
        .dec_is_end(dec_is_end),
        .dec_is_csr(dec_is_csr),
        .dec_is_yield(dec_is_yield),
        .dec_is_dispatch(dec_is_dispatch),
        .dec_is_wait_yield(dec_is_wait_yield),
        .dec_is_task_end(dec_is_task_end),
        .dec_is_task_start(dec_is_task_start)
        );

    npu_sched_regfile u_regfile(
        .clk(clk),
        .rst(rst),
        .task_sel(cur_task),
        .bank_clear(bank_clear),
        .we(dec_we),
        .waddr(dec_rd),
        .wdata(dec_is_csr ? csr_core_rdata : alu_result),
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

    npu_sched_csr u_csr(
        .clk(clk),
        .rst(rst),
        .host_we(csr_host_we),
        .host_re(csr_host_re),
        .host_addr(bus_addr),
        .host_wstrb(bus_wstrb),
        .host_wdata(bus_wdata),
        .host_rdata(csr_host_rdata),
        .core_csr_valid(csr_core_valid),
        .core_csr_funct3(dec_csr_funct3),
        .core_csr_addr(dec_csr_addr),
        .core_csr_wdata(csr_core_wdata),
        .core_csr_rs1_nz(csr_core_rs1_nz),
        .core_csr_rdata(csr_core_rdata),
        .running(running),
        .done_sticky(done_sticky),
        .dma_busy(dma_busy),
        .dma_ch0_cnt(dma_ch0_cnt),
        .dma_ch1_cnt(dma_ch1_cnt),
        .dma_ch0_busy(dma_ch0_busy),
        .dma_ch1_busy(dma_ch1_busy),
        .evt(evt_all),
        .done_set(done_set),
        .task_ready(task_ready_w),
        .task_free(task_free_w),
        .task_running(task_running_w),
        .task_waiting(task_waiting_w),
        .task_cur(cur_task),
        .evt_pending(evt_pending_w),
        .start_wr(start_wr),
        .clear_done(clear_done),
        .start_pc(start_pc_r),
        .pack_stride(pack_stride_r),
        .out_stride(out_stride_r),
        .imem_page(imem_page),
        .irq(irq)
        );

    npu_sched_task u_task(
        .clk(clk),
        .rst(rst),
        .clear_all(start_wr),
        .cur_task(cur_task),
        .evt_pending(evt_pending_w),
        .yield_en(yield_fire),
        .wait_en(wait_yield_enter),
        .wait_mask(dec_imm[15:0]),
        .end_en(task_end_fire),
        .start_en(task_start_fire),
        .start_slot(task_start_slot),
        .dispatch_en(dispatch_fire),
        .dispatch_slot(dispatch_target),
        .task_ready(task_ready_w),
        .task_free(task_free_w),
        .task_running(task_running_w),
        .task_waiting(task_waiting_w)
        );

    npu_sched_dma u_dma(
        .clk(clk),
        .rst(rst),
        .uop_valid(uop_valid),
        .uop_ch(uop_ch),
        .uop_op(uop_op),
        .uop_mode(uop_mode),
        .uop_src(uop_src),
        .uop_dst(uop_dst),
        .uop_len(uop_len),
        .uop_imm(uop_imm),
        .pack_stride(pack_stride_r),
        .out_stride(out_stride_r),
        .uop_ready(dma_uop_ready),
        .ch_done(dma_ch_done),
        .ch0_cnt(dma_ch0_cnt),
        .ch1_cnt(dma_ch1_cnt),
        .ch0_busy(dma_ch0_busy),
        .ch1_busy(dma_ch1_busy),
        .dma_busy(dma_busy),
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
