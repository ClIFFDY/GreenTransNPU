`timescale 1ns / 1ps

module npu_sched_dma(
    input clk, rst,
    // ==================== uop request from decoder ====================
    input uop_valid,
    input uop_ch,
    input [2:0] uop_op,
    input [2:0] uop_mode,
    input [19:0] uop_src,
    input [19:0] uop_dst,
    input [12:0] uop_len,
    input [31:0] uop_imm,
    input [15:0] pack_stride,
    input [15:0] out_stride,
    output reg uop_ready,
    output reg [1:0] ch_done,
    output reg [2:0] ch0_cnt,
    output reg [2:0] ch1_cnt,
    output reg ch0_busy,
    output reg ch1_busy,
    output reg dma_busy,
    // ==================== npu_fabric master port ====================
    input m_req_ready,
    input m_rvalid,
    input [127:0] m_rdata,
    output reg m_req_valid,
    output reg m_we,
    output reg [19:0] m_addr,
    output reg [15:0] m_wstrb,
    output reg [127:0] m_wdata,
    output reg m_rready
    );

    localparam ST_IDLE = 4'd0;
    localparam ST_D128_RREQ = 4'd1;
    localparam ST_D128_RWAIT = 4'd2;
    localparam ST_D128_WREQ = 4'd3;
    localparam ST_REG_W = 4'd4;
    localparam ST_D32_RREQ = 4'd5;
    localparam ST_D32_RWAIT = 4'd6;
    localparam ST_D32_W = 4'd7;
    localparam ST_D32_DEV_REQ = 4'd8;
    localparam ST_D32_DEV_WAIT = 4'd9;
    localparam ST_D32_MEM_W = 4'd10;
    localparam ST_P4_RREQ = 4'd11;
    localparam ST_P4_RWAIT = 4'd12;
    localparam ST_P4_OUT = 4'd13;
    localparam ST_D32_SCAT_W = 4'd14;

    localparam UOP_DMA128 = 3'd1;
    localparam UOP_DMA32 = 3'd2;
    localparam UOP_REG_W = 3'd3;
    localparam UOP_PACK4 = 3'd4;

    reg [3:0] state;
    reg [90:0] ch0_fifo [0:3];
    reg [90:0] ch1_fifo [0:3];
    reg [1:0] ch0_wptr;
    reg [1:0] ch0_rptr;
    reg [1:0] ch1_wptr;
    reg [1:0] ch1_rptr;
    reg [2:0] q0_cnt;
    reg [2:0] q1_cnt;
    reg active_ch;
    reg rr_ch;
    reg have_cmd;
    reg sel_ch;
    reg [2:0] h_op;
    reg [2:0] h_mode;
    reg [19:0] h_src;
    reg [19:0] h_dst;
    reg [12:0] h_len;
    reg [31:0] h_imm;
    reg bypass;
    reg push0;
    reg push1;
    reg pop0;
    reg pop1;
    reg [19:0] cur_src;
    reg [19:0] cur_dst;
    reg [13:0] rem;
    reg [2:0] mode_r;
    reg [31:0] imm_r;
    reg [1:0] lane;
    reg [1:0] scat_row;
    reg [127:0] data_buf;
    reg last_beat_r;
    reg [31:0] wr_word;
    reg [15:0] strb_mask;

    // PACK4 working registers.
    reg [1:0] p4_row;
    reg [3:0] p4_out;
    reg [127:0] p4_row0;
    reg [127:0] p4_row1;
    reg [127:0] p4_row2;
    reg [127:0] p4_row3;
    reg [19:0] p4_row_add;
    reg [7:0] p4_b0;
    reg [7:0] p4_b1;
    reg [7:0] p4_b2;
    reg [7:0] p4_b3;
    reg [31:0] p4_word;
    reg [127:0] p4_mem_word;
    reg [19:0] scat_addr;
    reg [31:0] scat_word;
    reg [31:0] scat_tw;
    reg [1:0] scat_lane;
    reg [3:0] p4_k;
    integer p4_q;

    // Command queues and per-channel status.
    always @(*) begin
        have_cmd = 1'b0;
        sel_ch = 1'b0;
        if((q0_cnt != 3'd0) && (q1_cnt != 3'd0)) begin
            have_cmd = 1'b1;
            sel_ch = rr_ch;
        end
        else if(q0_cnt != 3'd0) begin
            have_cmd = 1'b1;
            sel_ch = 1'b0;
        end
        else if(q1_cnt != 3'd0) begin
            have_cmd = 1'b1;
            sel_ch = 1'b1;
        end

        h_op = 3'd0;
        h_mode = 3'd0;
        h_src = 20'd0;
        h_dst = 20'd0;
        h_len = 13'd0;
        h_imm = 32'd0;
        if(have_cmd) begin
            if(sel_ch == 1'b1) begin
                h_op = ch1_fifo[ch1_rptr][90:88];
                h_mode = ch1_fifo[ch1_rptr][87:85];
                h_src = ch1_fifo[ch1_rptr][84:65];
                h_dst = ch1_fifo[ch1_rptr][64:45];
                h_len = ch1_fifo[ch1_rptr][44:32];
                h_imm = ch1_fifo[ch1_rptr][31:0];
            end
            else begin
                h_op = ch0_fifo[ch0_rptr][90:88];
                h_mode = ch0_fifo[ch0_rptr][87:85];
                h_src = ch0_fifo[ch0_rptr][84:65];
                h_dst = ch0_fifo[ch0_rptr][64:45];
                h_len = ch0_fifo[ch0_rptr][44:32];
                h_imm = ch0_fifo[ch0_rptr][31:0];
            end
        end

        uop_ready = 1'b0;
        if(!rst) begin
            if(uop_ch == 1'b0) begin
                uop_ready = (q0_cnt < 3'd4);
            end
            else begin
                uop_ready = (q1_cnt < 3'd4);
            end
        end

        bypass = (state == ST_IDLE) && (!have_cmd) && uop_valid && uop_ready;
        push0 = uop_valid && uop_ready && (!bypass) && (uop_ch == 1'b0);
        push1 = uop_valid && uop_ready && (!bypass) && (uop_ch == 1'b1);
        pop0 = (state == ST_IDLE) && have_cmd && (sel_ch == 1'b0);
        pop1 = (state == ST_IDLE) && have_cmd && (sel_ch == 1'b1);

        ch0_cnt = q0_cnt;
        ch1_cnt = q1_cnt;
        ch0_busy = (q0_cnt != 3'd0) ||
                   ((state != ST_IDLE) && (active_ch == 1'b0));
        ch1_busy = (q1_cnt != 3'd0) ||
                   ((state != ST_IDLE) && (active_ch == 1'b1));
        dma_busy = ch0_busy || ch1_busy;
    end

    always @(*) begin
        m_req_valid = 1'b0;
        m_we = 1'b0;
        m_addr = 20'd0;
        m_wstrb = 16'd0;
        m_wdata = 128'd0;
        m_rready = 1'b0;
        wr_word = 32'd0;
        strb_mask = 16'd0;
        p4_row_add = 20'd0;
        p4_b0 = 8'd0;
        p4_b1 = 8'd0;
        p4_b2 = 8'd0;
        p4_b3 = 8'd0;
        p4_word = 32'd0;
        p4_mem_word = 128'd0;
        p4_k = 4'd0;
        scat_addr = 20'd0;
        scat_word = 32'd0;
        scat_tw = 32'd0;
        scat_lane = 2'd0;

        // DMA32 mode3/4 scatter output address and word lanes.
        case(scat_row)
            2'd0: scat_addr = cur_dst;
            2'd1: scat_addr = cur_dst + {4'b0000, out_stride};
            2'd2: scat_addr = cur_dst + {3'b000, out_stride, 1'b0};
            default: scat_addr = cur_dst + {3'b000, out_stride, 1'b0} + {4'b0000, out_stride};
        endcase
        scat_lane = scat_addr[3:2];
        case(scat_row)
            2'd0: scat_word = data_buf[31:0];
            2'd1: scat_word = data_buf[63:32];
            2'd2: scat_word = data_buf[95:64];
            default: scat_word = data_buf[127:96];
        endcase
        case(scat_row)
            2'd0: scat_tw = {data_buf[103:96], data_buf[71:64], data_buf[39:32], data_buf[7:0]};
            2'd1: scat_tw = {data_buf[111:104], data_buf[79:72], data_buf[47:40], data_buf[15:8]};
            2'd2: scat_tw = {data_buf[119:112], data_buf[87:80], data_buf[55:48], data_buf[23:16]};
            default: scat_tw = {data_buf[127:120], data_buf[95:88], data_buf[63:56], data_buf[31:24]};
        endcase
        if(mode_r == 3'd6) begin
            scat_word = scat_tw;
        end

        // PACK4 row address offset = row_index * pack_stride.
        case(p4_row)
            2'd0: p4_row_add = 20'd0;
            2'd1: p4_row_add = {4'b0000, pack_stride};
            2'd2: p4_row_add = {3'b000, pack_stride, 1'b0};
            default: p4_row_add = {3'b000, pack_stride, 1'b0} + {4'b0000, pack_stride};
        endcase

        // PACK4 one 32-bit word: {row3[k], row2[k], row1[k], row0[k]}.
        p4_b0 = p4_row0[8*p4_out +: 8];
        p4_b1 = p4_row1[8*p4_out +: 8];
        p4_b2 = p4_row2[8*p4_out +: 8];
        p4_b3 = p4_row3[8*p4_out +: 8];
        p4_word = {p4_b3, p4_b2, p4_b1, p4_b0};

        // PACK4 128-bit memory output: four consecutive packed words.
        for(p4_q = 0; p4_q < 4; p4_q = p4_q + 1) begin
            p4_k = p4_out + p4_q;
            p4_mem_word[32*p4_q +: 32] = {
                p4_row3[8*p4_k +: 8],
                p4_row2[8*p4_k +: 8],
                p4_row1[8*p4_k +: 8],
                p4_row0[8*p4_k +: 8]
            };
        end

        case(state)
            ST_D128_RREQ: begin
                m_req_valid = 1'b1;
                m_we = 1'b0;
                m_addr = cur_src;
            end
            ST_D128_RWAIT: begin
                m_rready = 1'b1;
            end
            ST_D128_WREQ: begin
                m_req_valid = 1'b1;
                m_we = 1'b1;
                m_addr = cur_dst;
                m_wstrb = 16'b1111111111111111;
                m_wdata = data_buf;
            end
            ST_REG_W: begin
                m_req_valid = 1'b1;
                m_we = 1'b1;
                m_addr = cur_dst;
                m_wstrb = 16'b0000000000001111;
                m_wdata = {96'd0, imm_r};
            end
            ST_D32_RREQ: begin
                m_req_valid = 1'b1;
                m_we = 1'b0;
                m_addr = cur_src;
            end
            ST_D32_RWAIT: begin
                m_rready = 1'b1;
            end
            ST_D32_W: begin
                case(lane)
                    2'd0: wr_word = data_buf[31:0];
                    2'd1: wr_word = data_buf[63:32];
                    2'd2: wr_word = data_buf[95:64];
                    default: wr_word = data_buf[127:96];
                endcase
                m_req_valid = 1'b1;
                m_we = 1'b1;
                m_addr = cur_dst;
                m_wstrb = 16'b0000000000001111;
                m_wdata = {96'd0, wr_word};
            end
            ST_D32_DEV_REQ: begin
                m_req_valid = 1'b1;
                m_we = 1'b0;
                m_addr = cur_src;
            end
            ST_D32_DEV_WAIT: begin
                m_rready = 1'b1;
            end
            ST_D32_MEM_W: begin
                case(lane)
                    2'd0: strb_mask = 16'b0000000000001111;
                    2'd1: strb_mask = 16'b0000000011111111;
                    2'd2: strb_mask = 16'b0000111111111111;
                    default: strb_mask = 16'b1111111111111111;
                endcase
                m_req_valid = 1'b1;
                m_we = 1'b1;
                m_addr = cur_dst;
                m_wstrb = strb_mask;
                m_wdata = data_buf;
            end
            ST_P4_RREQ: begin
                m_req_valid = 1'b1;
                m_we = 1'b0;
                m_addr = cur_src + p4_row_add;
            end
            ST_P4_RWAIT: begin
                m_rready = 1'b1;
            end
            ST_P4_OUT: begin
                m_req_valid = 1'b1;
                m_we = 1'b1;
                m_addr = cur_dst;
                if(mode_r[0]) begin
                    m_wstrb = 16'b1111111111111111;
                    m_wdata = p4_mem_word;
                end
                else begin
                    m_wstrb = 16'b0000000000001111;
                    m_wdata = {96'd0, p4_word};
                end
            end
            ST_D32_SCAT_W: begin
                m_req_valid = 1'b1;
                m_we = 1'b1;
                m_addr = {scat_addr[19:4], 4'b0000};
                case(scat_lane)
                    2'd0: begin
                        m_wstrb = 16'b0000000000001111;
                        m_wdata = {96'd0, scat_word};
                    end
                    2'd1: begin
                        m_wstrb = 16'b0000000011110000;
                        m_wdata = {64'd0, scat_word, 32'd0};
                    end
                    2'd2: begin
                        m_wstrb = 16'b0000111100000000;
                        m_wdata = {32'd0, scat_word, 64'd0};
                    end
                    default: begin
                        m_wstrb = 16'b1111000000000000;
                        m_wdata = {scat_word, 96'd0};
                    end
                endcase
            end
            default: begin
            end
        endcase
    end

    always @(posedge clk) begin
        if(rst) begin
            state <= ST_IDLE;
            ch_done <= 2'b00;
            ch0_wptr <= 2'd0;
            ch0_rptr <= 2'd0;
            ch1_wptr <= 2'd0;
            ch1_rptr <= 2'd0;
            q0_cnt <= 3'd0;
            q1_cnt <= 3'd0;
            active_ch <= 1'b0;
            rr_ch <= 1'b0;
            cur_src <= 20'd0;
            cur_dst <= 20'd0;
            rem <= 14'd0;
            mode_r <= 3'd0;
            imm_r <= 32'd0;
            lane <= 2'd0;
            scat_row <= 2'd0;
            data_buf <= 128'd0;
            last_beat_r <= 1'b0;
            p4_row <= 2'd0;
            p4_out <= 4'd0;
            p4_row0 <= 128'd0;
            p4_row1 <= 128'd0;
            p4_row2 <= 128'd0;
            p4_row3 <= 128'd0;
        end
        else begin
            ch_done <= 2'b00;

            if(push0) begin
                ch0_fifo[ch0_wptr] <= {uop_op, uop_mode, uop_src, uop_dst, uop_len, uop_imm};
                ch0_wptr <= ch0_wptr + 2'd1;
            end
            if(push1) begin
                ch1_fifo[ch1_wptr] <= {uop_op, uop_mode, uop_src, uop_dst, uop_len, uop_imm};
                ch1_wptr <= ch1_wptr + 2'd1;
            end
            if(pop0) begin
                ch0_rptr <= ch0_rptr + 2'd1;
            end
            if(pop1) begin
                ch1_rptr <= ch1_rptr + 2'd1;
            end
            case({push0, pop0})
                2'b10: q0_cnt <= q0_cnt + 3'd1;
                2'b01: q0_cnt <= q0_cnt - 3'd1;
                default: q0_cnt <= q0_cnt;
            endcase
            case({push1, pop1})
                2'b10: q1_cnt <= q1_cnt + 3'd1;
                2'b01: q1_cnt <= q1_cnt - 3'd1;
                default: q1_cnt <= q1_cnt;
            endcase

            case(state)
                ST_IDLE: begin
                    if(have_cmd) begin
                        cur_src <= h_src;
                        cur_dst <= h_dst;
                        rem <= {1'b0, h_len} + 14'd1;
                        mode_r <= h_mode;
                        imm_r <= h_imm;
                        lane <= 2'd0;
                        scat_row <= 2'd0;
                        data_buf <= 128'd0;
                        last_beat_r <= 1'b0;
                        active_ch <= sel_ch;
                        rr_ch <= ~sel_ch;

                        if(h_op == UOP_DMA128) begin
                            state <= ST_D128_RREQ;
                        end
                        else if(h_op == UOP_DMA32) begin
                            if(h_mode[1]) begin
                                state <= ST_D32_DEV_REQ;
                            end
                            else begin
                                state <= ST_D32_RREQ;
                            end
                        end
                        else if(h_op == UOP_REG_W) begin
                            state <= ST_REG_W;
                        end
                        else if(h_op == UOP_PACK4) begin
                            p4_row <= 2'd0;
                            p4_out <= 4'd0;
                            p4_row0 <= 128'd0;
                            p4_row1 <= 128'd0;
                            p4_row2 <= 128'd0;
                            p4_row3 <= 128'd0;
                            state <= ST_P4_RREQ;
                        end
                        else begin
                            if(sel_ch == 1'b0) begin
                                ch_done <= 2'b01;
                            end
                            else begin
                                ch_done <= 2'b10;
                            end
                            state <= ST_IDLE;
                        end
                    end
                    else if(bypass) begin
                        cur_src <= uop_src;
                        cur_dst <= uop_dst;
                        rem <= {1'b0, uop_len} + 14'd1;
                        mode_r <= uop_mode;
                        imm_r <= uop_imm;
                        lane <= 2'd0;
                        scat_row <= 2'd0;
                        data_buf <= 128'd0;
                        last_beat_r <= 1'b0;
                        active_ch <= uop_ch;
                        rr_ch <= ~uop_ch;

                        if(uop_op == UOP_DMA128) begin
                            state <= ST_D128_RREQ;
                        end
                        else if(uop_op == UOP_DMA32) begin
                            if(uop_mode[1]) begin
                                state <= ST_D32_DEV_REQ;
                            end
                            else begin
                                state <= ST_D32_RREQ;
                            end
                        end
                        else if(uop_op == UOP_REG_W) begin
                            state <= ST_REG_W;
                        end
                        else if(uop_op == UOP_PACK4) begin
                            p4_row <= 2'd0;
                            p4_out <= 4'd0;
                            p4_row0 <= 128'd0;
                            p4_row1 <= 128'd0;
                            p4_row2 <= 128'd0;
                            p4_row3 <= 128'd0;
                            state <= ST_P4_RREQ;
                        end
                        else begin
                            if(uop_ch == 1'b0) begin
                                ch_done <= 2'b01;
                            end
                            else begin
                                ch_done <= 2'b10;
                            end
                            state <= ST_IDLE;
                        end
                    end
                end
                ST_D128_RREQ: begin
                    if(m_req_ready) begin
                        state <= ST_D128_RWAIT;
                    end
                end
                ST_D128_RWAIT: begin
                    if(m_rvalid) begin
                        data_buf <= m_rdata;
                        state <= ST_D128_WREQ;
                    end
                end
                ST_D128_WREQ: begin
                    if(m_req_ready) begin
                        if(rem == 14'd1) begin
                            if(active_ch == 1'b0) begin
                                ch_done <= 2'b01;
                            end
                            else begin
                                ch_done <= 2'b10;
                            end
                            state <= ST_IDLE;
                        end
                        else begin
                            rem <= rem - 14'd1;
                            cur_src <= cur_src + 20'd16;
                            cur_dst <= cur_dst + 20'd16;
                            state <= ST_D128_RREQ;
                        end
                    end
                end
                ST_REG_W: begin
                    if(m_req_ready) begin
                        if(active_ch == 1'b0) begin
                            ch_done <= 2'b01;
                        end
                        else begin
                            ch_done <= 2'b10;
                        end
                        state <= ST_IDLE;
                    end
                end
                ST_D32_RREQ: begin
                    if(m_req_ready) begin
                        state <= ST_D32_RWAIT;
                    end
                end
                ST_D32_RWAIT: begin
                    if(m_rvalid) begin
                        data_buf <= m_rdata;
                        lane <= 2'd0;
            scat_row <= 2'd0;
                        state <= ST_D32_W;
                    end
                end
                ST_D32_W: begin
                    if(m_req_ready) begin
                        if(rem == 14'd1) begin
                            if(active_ch == 1'b0) begin
                                ch_done <= 2'b01;
                            end
                            else begin
                                ch_done <= 2'b10;
                            end
                            state <= ST_IDLE;
                        end
                        else begin
                            rem <= rem - 14'd1;
                            if(mode_r[0]) begin
                                cur_dst <= cur_dst + 20'd4;
                            end
                            if(lane == 2'd3) begin
                                lane <= 2'd0;
            scat_row <= 2'd0;
                                cur_src <= cur_src + 20'd16;
                                state <= ST_D32_RREQ;
                            end
                            else begin
                                lane <= lane + 2'd1;
                            end
                        end
                    end
                end
                ST_D32_DEV_REQ: begin
                    if(m_req_ready) begin
                        state <= ST_D32_DEV_WAIT;
                    end
                end
                ST_D32_DEV_WAIT: begin
                    if(m_rvalid) begin
                        case(lane)
                            2'd0: data_buf[31:0] <= m_rdata[31:0];
                            2'd1: data_buf[63:32] <= m_rdata[31:0];
                            2'd2: data_buf[95:64] <= m_rdata[31:0];
                            default: data_buf[127:96] <= m_rdata[31:0];
                        endcase
                        rem <= rem - 14'd1;
                        if((lane == 2'd3) || (rem == 14'd1)) begin
                            if(rem == 14'd1) begin
                                last_beat_r <= 1'b1;
                            end
                            else begin
                                last_beat_r <= 1'b0;
                            end
                            if((mode_r == 3'd3) || (mode_r == 3'd6)) begin
                                scat_row <= 2'd0;
                                state <= ST_D32_SCAT_W;
                            end
                            else begin
                                state <= ST_D32_MEM_W;
                            end
                        end
                        else begin
                            lane <= lane + 2'd1;
                            cur_src <= cur_src + 20'd4;
                            state <= ST_D32_DEV_REQ;
                        end
                    end
                end
                ST_D32_MEM_W: begin
                    if(m_req_ready) begin
                        if(last_beat_r) begin
                            if(active_ch == 1'b0) begin
                                ch_done <= 2'b01;
                            end
                            else begin
                                ch_done <= 2'b10;
                            end
                            state <= ST_IDLE;
                        end
                        else begin
                            cur_dst <= cur_dst + 20'd16;
                            cur_src <= cur_src + 20'd4;
                            lane <= 2'd0;
            scat_row <= 2'd0;
                            data_buf <= 128'd0;
                            state <= ST_D32_DEV_REQ;
                        end
                    end
                end
                ST_P4_RREQ: begin
                    if(m_req_ready) begin
                        state <= ST_P4_RWAIT;
                    end
                end
                ST_P4_RWAIT: begin
                    if(m_rvalid) begin
                        case(p4_row)
                            2'd0: p4_row0 <= m_rdata;
                            2'd1: p4_row1 <= m_rdata;
                            2'd2: p4_row2 <= m_rdata;
                            default: p4_row3 <= m_rdata;
                        endcase
                        if(p4_row == 2'd3) begin
                            p4_row <= 2'd0;
                            p4_out <= 4'd0;
                            state <= ST_P4_OUT;
                        end
                        else begin
                            p4_row <= p4_row + 2'd1;
                            state <= ST_P4_RREQ;
                        end
                    end
                end
                ST_P4_OUT: begin
                    if(m_req_ready) begin
                        if(mode_r[0]) begin
                            if(rem <= 14'd4) begin
                                if(active_ch == 1'b0) begin
                                    ch_done <= 2'b01;
                                end
                                else begin
                                    ch_done <= 2'b10;
                                end
                                state <= ST_IDLE;
                            end
                            else begin
                                rem <= rem - 14'd4;
                                cur_dst <= cur_dst + 20'd16;
                                if(p4_out == 4'd12) begin
                                    p4_out <= 4'd0;
                                    cur_src <= cur_src + 20'd16;
                                    p4_row <= 2'd0;
                                    state <= ST_P4_RREQ;
                                end
                                else begin
                                    p4_out <= p4_out + 4'd4;
                                end
                            end
                        end
                        else begin
                            if(rem == 14'd1) begin
                                if(active_ch == 1'b0) begin
                                    ch_done <= 2'b01;
                                end
                                else begin
                                    ch_done <= 2'b10;
                                end
                                state <= ST_IDLE;
                            end
                            else begin
                                rem <= rem - 14'd1;
                                if(p4_out == 4'd15) begin
                                    p4_out <= 4'd0;
                                    cur_src <= cur_src + 20'd16;
                                    p4_row <= 2'd0;
                                    state <= ST_P4_RREQ;
                                end
                                else begin
                                    p4_out <= p4_out + 4'd1;
                                end
                            end
                        end
                    end
                end
                ST_D32_SCAT_W: begin
                    if(m_req_ready) begin
                        if(scat_row == 2'd3) begin
                            if(active_ch == 1'b0) begin
                                ch_done <= 2'b01;
                            end
                            else begin
                                ch_done <= 2'b10;
                            end
                            state <= ST_IDLE;
                        end
                        else begin
                            scat_row <= scat_row + 2'd1;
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
