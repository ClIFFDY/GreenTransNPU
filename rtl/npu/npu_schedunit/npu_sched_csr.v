`timescale 1ns / 1ps

module npu_sched_csr(
    input clk, rst,
    // ==================== host CSR access ====================
    input host_we,
    input host_re,
    input [11:0] host_addr,
    input [3:0] host_wstrb,
    input [31:0] host_wdata,
    output reg [31:0] host_rdata,
    // ==================== core CSR access (Zicsr) ====================
    input core_csr_valid,
    input [2:0] core_csr_funct3,
    input [11:0] core_csr_addr,
    input [31:0] core_csr_wdata,
    input core_csr_rs1_nz,
    output reg [31:0] core_csr_rdata,
    // ==================== status / event inputs ====================
    input running,
    input done_sticky,
    input dma_busy,
    input [2:0] dma_ch0_cnt,
    input [2:0] dma_ch1_cnt,
    input dma_ch0_busy,
    input dma_ch1_busy,
    input [15:0] evt,
    input done_set,
    input [3:0] task_ready,
    input [3:0] task_free,
    input [3:0] task_running,
    input [3:0] task_waiting,
    input [1:0] task_cur,
    // ==================== outputs to scheduler core ====================
    output reg start_wr,
    output reg clear_done,
    output reg [9:0] start_pc,
    output reg [15:0] pack_stride,
    output reg [15:0] out_stride,
    output reg [1:0] imem_page,
    output reg [15:0] evt_pending,
    output reg irq
    );

    // Host memory-mapped CSR window (12-bit scheduler bus address):
    //   0x800 : CTRL       (bit0 start, bit1 clear done)
    //   0x804 : STATUS     (bit0 done sticky, bit1 busy)
    //   0x808 : PACK_STRIDE[15:0]
    //   0x80C : START_PC[7:0]
    //   0x810 : OUT_STRIDE[15:0]
    //   0x814 : EVT        (bit15:0 pending, write 1 to clear)
    //   0x818 : IMEM_PAGE  (bit1:0 page select for 0x000..0x7FF)
    //   0x81C : DMA_STATUS (ch0/ch1 queued counts, busy flags)
    //   0x820 : TASK_STATUS [3:0] ready, [7:4] free, [11:8] running, [15:12] waiting
    //   0x824 : TASK_CUR[1:0]
    //   0x828 : IRQ_STATUS (W1C; [4:0] hw evt, [16] scheduler done)
    //   0x82C : IRQ_EN     ([4:0] hw evt, [16] scheduler done)
    localparam CSR_CTRL = 12'd2048;
    localparam CSR_STATUS = 12'd2052;
    localparam CSR_PACK_STRIDE = 12'd2056;
    localparam CSR_START_PC = 12'd2060;
    localparam CSR_OUT_STRIDE = 12'd2064;
    localparam CSR_EVT = 12'd2068;
    localparam CSR_IMEM_PAGE = 12'd2072;
    localparam CSR_DMA_STATUS = 12'd2076;
    localparam CSR_TASK_STATUS = 12'd2080;
    localparam CSR_TASK_CUR = 12'd2084;
    localparam CSR_IRQ_STATUS = 12'd2088;
    localparam CSR_IRQ_EN = 12'd2092;

    // Zicsr funct3 encodings (RV32 style):
    //   001 CSRRW   010 CSRRS   011 CSRRC
    //   101 CSRRWI  110 CSRRSI  111 CSRRCI
    localparam CSR_OP_RW = 3'b001;
    localparam CSR_OP_RS = 3'b010;
    localparam CSR_OP_RC = 3'b011;
    localparam CSR_OP_RWI = 3'b101;
    localparam CSR_OP_RSI = 3'b110;
    localparam CSR_OP_RCI = 3'b111;

    reg [15:0] evt_pending_r;
    reg [15:0] evt_prev_r;
    reg [15:0] host_evt_clear;
    reg [15:0] evt_next;
    reg core_wr_en;
    reg [31:0] dma_status_val;
    reg [31:0] task_status_val;
    reg [4:0] irq_evt_latch;
    reg irq_done_latch;
    reg [4:0] irq_en_evt;
    reg irq_en_done;
    reg [4:0] irq_evt_rise;
    reg [4:0] irq_evt_clear;
    reg irq_done_clear;
    reg [31:0] irq_status_val;
    reg [31:0] irq_en_val;

    always @(*) begin
        evt_pending = evt_pending_r;
        dma_status_val = 32'd0;
        dma_status_val[2:0] = dma_ch0_cnt;
        dma_status_val[6:4] = dma_ch1_cnt;
        dma_status_val[7] = dma_busy;
        dma_status_val[8] = dma_ch0_busy;
        dma_status_val[9] = dma_ch1_busy;
        task_status_val = {16'd0, task_waiting, task_running, task_free, task_ready};
        irq_status_val = {15'd0, irq_done_latch, 11'd0, irq_evt_latch};
        irq_en_val = {15'd0, irq_en_done, 11'd0, irq_en_evt};
        irq_evt_rise = evt[4:0] & (~evt_prev_r[4:0]);
        irq_evt_clear = 5'd0;
        irq_done_clear = 1'b0;
        if(host_we && (host_addr == CSR_IRQ_STATUS)) begin
            if(host_wstrb[0]) begin
                irq_evt_clear = host_wdata[4:0];
            end
            if(host_wstrb[2] && host_wdata[16]) begin
                irq_done_clear = 1'b1;
            end
        end
        irq = (irq_done_latch && irq_en_done) ||
              ((irq_evt_latch & irq_en_evt) != 5'd0);
    end

    // Host CTRL decode: start / clear done pulses.
    always @(*) begin
        start_wr = 1'b0;
        clear_done = 1'b0;
        if(host_we && (host_addr == CSR_CTRL) && host_wstrb[0]) begin
            start_wr = host_wdata[0];
            clear_done = host_wdata[1];
        end
    end

    // Host read mux.
    always @(*) begin
        host_rdata = 32'd0;
        if(host_re) begin
            if(host_addr == CSR_STATUS) begin
                host_rdata = {29'd0, dma_busy, running, done_sticky};
            end
            else if(host_addr == CSR_PACK_STRIDE) begin
                host_rdata = {16'd0, pack_stride};
            end
            else if(host_addr == CSR_OUT_STRIDE) begin
                host_rdata = {16'd0, out_stride};
            end
            else if(host_addr == CSR_START_PC) begin
                host_rdata = {22'd0, start_pc};
            end
            else if(host_addr == CSR_EVT) begin
                host_rdata = {16'd0, evt_pending_r};
            end
            else if(host_addr == CSR_IMEM_PAGE) begin
                host_rdata = {30'd0, imem_page};
            end
            else if(host_addr == CSR_DMA_STATUS) begin
                host_rdata = dma_status_val;
            end
            else if(host_addr == CSR_TASK_STATUS) begin
                host_rdata = task_status_val;
            end
            else if(host_addr == CSR_TASK_CUR) begin
                host_rdata = {30'd0, task_cur};
            end
            else if(host_addr == CSR_IRQ_STATUS) begin
                host_rdata = irq_status_val;
            end
            else if(host_addr == CSR_IRQ_EN) begin
                host_rdata = irq_en_val;
            end
        end
    end

    // Core CSR read mux and write enable.
    always @(*) begin
        core_csr_rdata = 32'd0;
        if(core_csr_addr == CSR_STATUS) begin
            core_csr_rdata = {29'd0, dma_busy, running, done_sticky};
        end
        else if(core_csr_addr == CSR_PACK_STRIDE) begin
            core_csr_rdata = {16'd0, pack_stride};
        end
        else if(core_csr_addr == CSR_OUT_STRIDE) begin
            core_csr_rdata = {16'd0, out_stride};
        end
        else if(core_csr_addr == CSR_START_PC) begin
            core_csr_rdata = {22'd0, start_pc};
        end
        else if(core_csr_addr == CSR_EVT) begin
            core_csr_rdata = {16'd0, evt_pending_r};
        end
        else if(core_csr_addr == CSR_IMEM_PAGE) begin
            core_csr_rdata = {30'd0, imem_page};
        end
        else if(core_csr_addr == CSR_DMA_STATUS) begin
            core_csr_rdata = dma_status_val;
        end
        else if(core_csr_addr == CSR_TASK_STATUS) begin
            core_csr_rdata = task_status_val;
        end
        else if(core_csr_addr == CSR_TASK_CUR) begin
            core_csr_rdata = {30'd0, task_cur};
        end
        else if(core_csr_addr == CSR_IRQ_STATUS) begin
            core_csr_rdata = irq_status_val;
        end
        else if(core_csr_addr == CSR_IRQ_EN) begin
            core_csr_rdata = irq_en_val;
        end

        core_wr_en = 1'b0;
        if(core_csr_valid) begin
            if((core_csr_funct3 == CSR_OP_RW) || (core_csr_funct3 == CSR_OP_RWI)) begin
                core_wr_en = 1'b1;
            end
            else if((core_csr_funct3 == CSR_OP_RS) || (core_csr_funct3 == CSR_OP_RC) ||
                    (core_csr_funct3 == CSR_OP_RSI) || (core_csr_funct3 == CSR_OP_RCI)) begin
                core_wr_en = core_csr_rs1_nz;
            end
        end
    end

    // EVT next value: host W1C, core Zicsr RMW, hardware rising edge set (highest priority).
    always @(*) begin
        host_evt_clear = 16'd0;
        if(host_we && (host_addr == CSR_EVT)) begin
            if(host_wstrb[0]) begin
                host_evt_clear[7:0] = host_wdata[7:0];
            end
            if(host_wstrb[1]) begin
                host_evt_clear[15:8] = host_wdata[15:8];
            end
        end
        evt_next = evt_pending_r & (~host_evt_clear);
        if(core_wr_en && (core_csr_addr == CSR_EVT)) begin
            case(core_csr_funct3)
                CSR_OP_RW, CSR_OP_RWI: begin
                    evt_next = core_csr_wdata[15:0];
                end
                CSR_OP_RS, CSR_OP_RSI: begin
                    evt_next = evt_next | core_csr_wdata[15:0];
                end
                CSR_OP_RC, CSR_OP_RCI: begin
                    evt_next = evt_next & (~core_csr_wdata[15:0]);
                end
                default: begin
                    evt_next = evt_next;
                end
            endcase
        end
        evt_next = evt_next | (evt & (~evt_prev_r));
    end

    always @(posedge clk) begin
        if(rst) begin
            start_pc <= 10'd0;
            pack_stride <= 16'd0;
            out_stride <= 16'd0;
            imem_page <= 2'd0;
            evt_pending_r <= 16'd0;
            evt_prev_r <= 16'd0;
            irq_evt_latch <= 5'd0;
            irq_done_latch <= 1'b0;
            irq_en_evt <= 5'd0;
            irq_en_done <= 1'b0;
        end
        else begin
            evt_prev_r <= evt;
            evt_pending_r <= evt_next;
            irq_evt_latch <= (irq_evt_latch & (~irq_evt_clear)) | irq_evt_rise;
            irq_done_latch <= (irq_done_latch & (~irq_done_clear)) | done_set;

            if(host_we && (host_addr == CSR_IRQ_EN)) begin
                if(host_wstrb[0]) begin
                    irq_en_evt <= host_wdata[4:0];
                end
                if(host_wstrb[2]) begin
                    irq_en_done <= host_wdata[16];
                end
            end

            if(core_wr_en && (core_csr_addr == CSR_START_PC)) begin
                case(core_csr_funct3)
                    CSR_OP_RW, CSR_OP_RWI: begin
                        start_pc <= core_csr_wdata[9:0];
                    end
                    CSR_OP_RS, CSR_OP_RSI: begin
                        start_pc <= start_pc | core_csr_wdata[9:0];
                    end
                    CSR_OP_RC, CSR_OP_RCI: begin
                        start_pc <= start_pc & (~core_csr_wdata[9:0]);
                    end
                    default: begin
                        start_pc <= start_pc;
                    end
                endcase
            end
            else if(host_we && (host_addr == CSR_START_PC)) begin
                if(host_wstrb[0]) begin
                    start_pc[7:0] <= host_wdata[7:0];
                end
                if(host_wstrb[1]) begin
                    start_pc[9:8] <= host_wdata[9:8];
                end
            end

            if(core_wr_en && (core_csr_addr == CSR_PACK_STRIDE)) begin
                case(core_csr_funct3)
                    CSR_OP_RW, CSR_OP_RWI: begin
                        pack_stride <= core_csr_wdata[15:0];
                    end
                    CSR_OP_RS, CSR_OP_RSI: begin
                        pack_stride <= pack_stride | core_csr_wdata[15:0];
                    end
                    CSR_OP_RC, CSR_OP_RCI: begin
                        pack_stride <= pack_stride & (~core_csr_wdata[15:0]);
                    end
                    default: begin
                        pack_stride <= pack_stride;
                    end
                endcase
            end
            else if(host_we && (host_addr == CSR_PACK_STRIDE)) begin
                if(host_wstrb[0]) begin
                    pack_stride[7:0] <= host_wdata[7:0];
                end
                if(host_wstrb[1]) begin
                    pack_stride[15:8] <= host_wdata[15:8];
                end
            end

            if(core_wr_en && (core_csr_addr == CSR_OUT_STRIDE)) begin
                case(core_csr_funct3)
                    CSR_OP_RW, CSR_OP_RWI: begin
                        out_stride <= core_csr_wdata[15:0];
                    end
                    CSR_OP_RS, CSR_OP_RSI: begin
                        out_stride <= out_stride | core_csr_wdata[15:0];
                    end
                    CSR_OP_RC, CSR_OP_RCI: begin
                        out_stride <= out_stride & (~core_csr_wdata[15:0]);
                    end
                    default: begin
                        out_stride <= out_stride;
                    end
                endcase
            end
            else if(host_we && (host_addr == CSR_OUT_STRIDE)) begin
                if(host_wstrb[0]) begin
                    out_stride[7:0] <= host_wdata[7:0];
                end
                if(host_wstrb[1]) begin
                    out_stride[15:8] <= host_wdata[15:8];
                end
            end

            if(core_wr_en && (core_csr_addr == CSR_IMEM_PAGE)) begin
                case(core_csr_funct3)
                    CSR_OP_RW, CSR_OP_RWI: begin
                        imem_page <= core_csr_wdata[1:0];
                    end
                    CSR_OP_RS, CSR_OP_RSI: begin
                        imem_page <= imem_page | core_csr_wdata[1:0];
                    end
                    CSR_OP_RC, CSR_OP_RCI: begin
                        imem_page <= imem_page & (~core_csr_wdata[1:0]);
                    end
                    default: begin
                        imem_page <= imem_page;
                    end
                endcase
            end
            else if(host_we && (host_addr == CSR_IMEM_PAGE)) begin
                if(host_wstrb[0]) begin
                    imem_page <= host_wdata[1:0];
                end
            end
        end
    end
endmodule
