`timescale 1ns / 1ps

module npu_sched_dma(
    input clk, rst,
    // ==================== uop request from decoder ====================
    input uop_valid,
    input [2:0] uop_op,
    input [2:0] uop_mode,
    input [17:0] uop_src,
    input [17:0] uop_dst,
    input [12:0] uop_len,
    input [31:0] uop_imm,
    input [15:0] pack_stride,
    output reg uop_ready,
    output reg uop_done,
    // ==================== npu_fabric master port ====================
    input m_req_ready,
    input m_rvalid,
    input [127:0] m_rdata,
    output reg m_req_valid,
    output reg m_we,
    output reg [17:0] m_addr,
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

    localparam UOP_DMA128 = 3'd1;
    localparam UOP_DMA32 = 3'd2;
    localparam UOP_REG_W = 3'd3;
    localparam UOP_PACK4 = 3'd4;

    reg [3:0] state;
    reg [17:0] cur_src;
    reg [17:0] cur_dst;
    reg [13:0] rem;
    reg [2:0] mode_r;
    reg [31:0] imm_r;
    reg [1:0] lane;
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
    reg [17:0] p4_row_add;
    reg [7:0] p4_b0;
    reg [7:0] p4_b1;
    reg [7:0] p4_b2;
    reg [7:0] p4_b3;
    reg [31:0] p4_word;
    reg [127:0] p4_mem_word;
    reg [3:0] p4_k;
    integer p4_q;

    always @(*) begin
        uop_ready = 1'b0;
        m_req_valid = 1'b0;
        m_we = 1'b0;
        m_addr = 18'd0;
        m_wstrb = 16'd0;
        m_wdata = 128'd0;
        m_rready = 1'b0;
        wr_word = 32'd0;
        strb_mask = 16'd0;
        p4_row_add = 18'd0;
        p4_b0 = 8'd0;
        p4_b1 = 8'd0;
        p4_b2 = 8'd0;
        p4_b3 = 8'd0;
        p4_word = 32'd0;
        p4_mem_word = 128'd0;
        p4_k = 4'd0;

        if(!rst && (state == ST_IDLE)) begin
            uop_ready = 1'b1;
        end

        // PACK4 row address offset = row_index * pack_stride.
        case(p4_row)
            2'd0: p4_row_add = 18'd0;
            2'd1: p4_row_add = {2'b00, pack_stride};
            2'd2: p4_row_add = {1'b0, pack_stride, 1'b0};
            default: p4_row_add = {1'b0, pack_stride, 1'b0} + {2'b00, pack_stride};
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
            default: begin
            end
        endcase
    end

    always @(posedge clk) begin
        if(rst) begin
            state <= ST_IDLE;
            uop_done <= 1'b0;
            cur_src <= 18'd0;
            cur_dst <= 18'd0;
            rem <= 14'd0;
            mode_r <= 3'd0;
            imm_r <= 32'd0;
            lane <= 2'd0;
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
            uop_done <= 1'b0;

            case(state)
                ST_IDLE: begin
                    if(uop_valid && uop_ready) begin
                        cur_src <= uop_src;
                        cur_dst <= uop_dst;
                        rem <= {1'b0, uop_len} + 14'd1;
                        mode_r <= uop_mode;
                        imm_r <= uop_imm;
                        lane <= 2'd0;
                        data_buf <= 128'd0;
                        last_beat_r <= 1'b0;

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
                            uop_done <= 1'b1;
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
                            uop_done <= 1'b1;
                            state <= ST_IDLE;
                        end
                        else begin
                            rem <= rem - 14'd1;
                            cur_src <= cur_src + 18'd16;
                            cur_dst <= cur_dst + 18'd16;
                            state <= ST_D128_RREQ;
                        end
                    end
                end
                ST_REG_W: begin
                    if(m_req_ready) begin
                        uop_done <= 1'b1;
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
                        state <= ST_D32_W;
                    end
                end
                ST_D32_W: begin
                    if(m_req_ready) begin
                        if(rem == 14'd1) begin
                            uop_done <= 1'b1;
                            state <= ST_IDLE;
                        end
                        else begin
                            rem <= rem - 14'd1;
                            if(mode_r[0]) begin
                                cur_dst <= cur_dst + 18'd4;
                            end
                            if(lane == 2'd3) begin
                                lane <= 2'd0;
                                cur_src <= cur_src + 18'd16;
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
                            state <= ST_D32_MEM_W;
                        end
                        else begin
                            lane <= lane + 2'd1;
                            cur_src <= cur_src + 18'd4;
                            state <= ST_D32_DEV_REQ;
                        end
                    end
                end
                ST_D32_MEM_W: begin
                    if(m_req_ready) begin
                        if(last_beat_r) begin
                            uop_done <= 1'b1;
                            state <= ST_IDLE;
                        end
                        else begin
                            cur_dst <= cur_dst + 18'd16;
                            cur_src <= cur_src + 18'd4;
                            lane <= 2'd0;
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
                                uop_done <= 1'b1;
                                state <= ST_IDLE;
                            end
                            else begin
                                rem <= rem - 14'd4;
                                cur_dst <= cur_dst + 18'd16;
                                if(p4_out == 4'd12) begin
                                    p4_out <= 4'd0;
                                    cur_src <= cur_src + 18'd16;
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
                                uop_done <= 1'b1;
                                state <= ST_IDLE;
                            end
                            else begin
                                rem <= rem - 14'd1;
                                if(p4_out == 4'd15) begin
                                    p4_out <= 4'd0;
                                    cur_src <= cur_src + 18'd16;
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
                default: begin
                    state <= ST_IDLE;
                end
            endcase
        end
    end
endmodule
