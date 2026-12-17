`timescale 1ns / 1ps

module npu_sched_cpu_decoder(
    input clk, rst,
    // ==================== fetch side ====================
    input [63:0] instr,
    input [9:0] fetch_pc,
    input flush,
    input hold,
    output reg fetch_stop,
    // ==================== registered decode result ====================
    output reg dec_valid,
    output reg [4:0] dec_op,
    output reg [9:0] dec_pc,
    output reg [2:0] dec_mode,
    output reg [6:0] dec_aux,
    output reg [17:0] dec_src,
    output reg [17:0] dec_dst,
    output reg [12:0] dec_len,
    output reg [31:0] dec_imm,
    output reg [2:0] dec_rs1,
    output reg [2:0] dec_rs2,
    output reg [2:0] dec_rs3,
    output reg [2:0] dec_rd,
    output reg [2:0] dec_csr_funct3,
    output reg [11:0] dec_csr_addr,
    output reg [4:0] dec_csr_zimm,
    output reg dec_csr_imm,
    // ==================== decoded control ====================
    output reg dec_we,
    output reg dec_is_dma,
    output reg dec_is_wait,
    output reg dec_is_end,
    output reg dec_is_csr,
    output reg dec_is_yield,
    output reg dec_is_dispatch,
    output reg dec_is_wait_yield,
    output reg dec_is_task_end,
    output reg dec_is_task_start
    );

    // Opcodes 0..6 keep the legacy scheduler primitive encoding.
    //   M-format: [63:59]op [58:56]mode [55:38]src[17:0] [37:20]dst[17:0]
    //             [19:7]len[12:0] [6:0]aux
    //   I-format: [63:59]op [58:56]mode [55:38]addr[17:0] [37:6]imm[31:0]
    //             [5:0]aux
    // Opcodes 7..24 are the CPU ALU/branch instructions:
    //   [63:59]op [58:56]rd [55:53]rs1 [52:50]rs2 [49:18]imm[31:0]
    //   [17:0]reserved
    // Opcode 25 is the Zicsr-style CSR instruction:
    //   [63:59]op [58:56]funct3 [55:53]rd [52:48]rs1/zimm[4:0]
    //   [47:36]csr_addr[11:0] [35:0]reserved
    // Opcodes 26..30 are task context / scheduling instructions:
    //   YIELD       : save PC+1, state=READY, switch to task 0
    //   DISPATCH    : rs1[1:0] = target task, save PC+1, switch
    //   WAIT_YIELD  : I-format imm[15:0] = event mask; switch if not hit
    //   TASK_END    : state=FREE, switch to task 0
    //   TASK_START  : rs1[1:0] = slot, rs2[9:0] = entry PC, state=READY
    // Branch/JAL immediate is a signed word offset from this instruction PC.
    localparam OP_NOP = 5'd0;
    localparam OP_DMA128 = 5'd1;
    localparam OP_DMA32 = 5'd2;
    localparam OP_REG_W = 5'd3;
    localparam OP_WAIT_EVT = 5'd4;
    localparam OP_END = 5'd5;
    localparam OP_PACK4 = 5'd6;
    localparam OP_ADDI = 5'd7;
    localparam OP_ADD = 5'd8;
    localparam OP_SUB = 5'd9;
    localparam OP_AND = 5'd10;
    localparam OP_OR = 5'd11;
    localparam OP_XOR = 5'd12;
    localparam OP_SLL = 5'd13;
    localparam OP_SRL = 5'd14;
    localparam OP_SRA = 5'd15;
    localparam OP_SLT = 5'd16;
    localparam OP_SLTU = 5'd17;
    localparam OP_BEQ = 5'd18;
    localparam OP_BNE = 5'd19;
    localparam OP_BLT = 5'd20;
    localparam OP_BGE = 5'd21;
    localparam OP_BLTU = 5'd22;
    localparam OP_BGEU = 5'd23;
    localparam OP_JAL = 5'd24;
    localparam OP_CSR = 5'd25;
    localparam OP_YIELD = 5'd26;
    localparam OP_DISPATCH = 5'd27;
    localparam OP_WAIT_YIELD = 5'd28;
    localparam OP_TASK_END = 5'd29;
    localparam OP_TASK_START = 5'd30;
    // AUX bits for M-format DMA/PACK4:
    //   aux[0]=1 -> src field[2:0] selects GPR for src
    //   aux[1]=1 -> dst field[2:0] selects GPR for dst
    //   aux[2]=1 -> len field[2:0] selects GPR for len
    //   aux[3]   -> DMA channel select (0 or 1)
    // AUX bits for I-format REG_W:
    //   aux[0]=1 -> imm field[2:0] selects GPR for imm
    //   aux[1]=1 -> addr field[2:0] selects GPR for dst
    //   aux[3]   -> DMA channel select (0 or 1)

    reg [4:0] op_c;
    reg [2:0] mode_c;
    reg [6:0] aux_c;
    reg [17:0] src_c;
    reg [17:0] dst_c;
    reg [12:0] len_c;
    reg [31:0] imm_c;
    reg [2:0] rs1_c;
    reg [2:0] rs2_c;
    reg [2:0] rs3_c;
    reg [2:0] rd_c;
    reg [2:0] csr_funct3_c;
    reg [11:0] csr_addr_c;
    reg [4:0] csr_zimm_c;
    reg csr_imm_c;

    always @(*) begin
        op_c = instr[63:59];
        mode_c = 3'd0;
        aux_c = 7'd0;
        src_c = 18'd0;
        dst_c = 18'd0;
        len_c = 13'd0;
        imm_c = 32'd0;
        rs1_c = 3'd0;
        rs2_c = 3'd0;
        rs3_c = 3'd0;
        rd_c = 3'd0;
        csr_funct3_c = 3'd0;
        csr_addr_c = 12'd0;
        csr_zimm_c = 5'd0;
        csr_imm_c = 1'b0;

        case(op_c)
            OP_DMA128: begin
                mode_c = instr[58:56];
                src_c = instr[55:38];
                dst_c = instr[37:20];
                len_c = instr[19:7];
                aux_c = instr[6:0];
                rs1_c = instr[40:38];
                rs2_c = instr[22:20];
                rs3_c = instr[9:7];
            end
            OP_DMA32: begin
                mode_c = instr[58:56];
                src_c = instr[55:38];
                dst_c = instr[37:20];
                len_c = instr[19:7];
                aux_c = instr[6:0];
                rs1_c = instr[40:38];
                rs2_c = instr[22:20];
                rs3_c = instr[9:7];
            end
            OP_PACK4: begin
                mode_c = instr[58:56];
                src_c = instr[55:38];
                dst_c = instr[37:20];
                len_c = instr[19:7];
                aux_c = instr[6:0];
                rs1_c = instr[40:38];
                rs2_c = instr[22:20];
                rs3_c = instr[9:7];
            end
            OP_REG_W: begin
                mode_c = instr[58:56];
                dst_c = instr[55:38];
                imm_c = instr[37:6];
                aux_c = {1'b0, instr[5:0]};
                rs1_c = instr[8:6];
                rs2_c = instr[40:38];
            end
            OP_WAIT_EVT: begin
                imm_c = instr[37:6];
            end
            OP_WAIT_YIELD: begin
                imm_c = instr[37:6];
            end
            OP_NOP: begin
            end
            OP_END: begin
            end
            OP_CSR: begin
                rd_c = instr[55:53];
                csr_imm_c = instr[58];
                if(instr[58]) begin
                    rs1_c = 3'd0;
                end
                else begin
                    rs1_c = instr[50:48];
                end
                csr_funct3_c = instr[58:56];
                csr_addr_c = instr[47:36];
                csr_zimm_c = instr[52:48];
            end
            default: begin
                rd_c = instr[58:56];
                rs1_c = instr[55:53];
                rs2_c = instr[52:50];
                imm_c = instr[49:18];
            end
        endcase
    end

    always @(*) begin
        fetch_stop = (instr[63:59] > 5'd30);

        dec_we = 1'b0;
        dec_is_dma = 1'b0;
        dec_is_wait = 1'b0;
        dec_is_end = 1'b0;
        dec_is_csr = 1'b0;
        dec_is_yield = 1'b0;
        dec_is_dispatch = 1'b0;
        dec_is_wait_yield = 1'b0;
        dec_is_task_end = 1'b0;
        dec_is_task_start = 1'b0;
        if(dec_valid) begin
            case(dec_op)
                OP_DMA128, OP_DMA32, OP_REG_W, OP_PACK4: begin
                    dec_is_dma = 1'b1;
                end
                OP_WAIT_EVT: begin
                    dec_is_wait = 1'b1;
                end
                OP_END: begin
                    dec_is_end = 1'b1;
                end
                OP_ADDI, OP_ADD, OP_SUB, OP_AND, OP_OR, OP_XOR,
                OP_SLL, OP_SRL, OP_SRA, OP_SLT, OP_SLTU, OP_JAL: begin
                    dec_we = 1'b1;
                end
                OP_CSR: begin
                    dec_we = 1'b1;
                    dec_is_csr = 1'b1;
                end
                OP_YIELD: begin
                    dec_is_yield = 1'b1;
                end
                OP_DISPATCH: begin
                    dec_is_dispatch = 1'b1;
                end
                OP_WAIT_YIELD: begin
                    dec_is_wait_yield = 1'b1;
                end
                OP_TASK_END: begin
                    dec_is_task_end = 1'b1;
                end
                OP_TASK_START: begin
                    dec_is_task_start = 1'b1;
                end
                default: begin
                end
            endcase
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            dec_valid <= 1'b0;
            dec_op <= 5'd0;
            dec_pc <= 10'd0;
            dec_mode <= 3'd0;
            dec_aux <= 7'd0;
            dec_src <= 18'd0;
            dec_dst <= 18'd0;
            dec_len <= 13'd0;
            dec_imm <= 32'd0;
            dec_rs1 <= 3'd0;
            dec_rs2 <= 3'd0;
            dec_rs3 <= 3'd0;
            dec_rd <= 3'd0;
            dec_csr_funct3 <= 3'd0;
            dec_csr_addr <= 12'd0;
            dec_csr_zimm <= 5'd0;
            dec_csr_imm <= 1'b0;
        end
        else if(flush) begin
            dec_valid <= 1'b0;
            dec_op <= 5'd0;
            dec_pc <= 10'd0;
            dec_mode <= 3'd0;
            dec_aux <= 7'd0;
            dec_src <= 18'd0;
            dec_dst <= 18'd0;
            dec_len <= 13'd0;
            dec_imm <= 32'd0;
            dec_rs1 <= 3'd0;
            dec_rs2 <= 3'd0;
            dec_rs3 <= 3'd0;
            dec_rd <= 3'd0;
            dec_csr_funct3 <= 3'd0;
            dec_csr_addr <= 12'd0;
            dec_csr_zimm <= 5'd0;
            dec_csr_imm <= 1'b0;
        end
        else if(!hold) begin
            dec_valid <= !fetch_stop;
            dec_op <= op_c;
            dec_pc <= fetch_pc;
            dec_mode <= mode_c;
            dec_aux <= aux_c;
            dec_src <= src_c;
            dec_dst <= dst_c;
            dec_len <= len_c;
            dec_imm <= imm_c;
            dec_rs1 <= rs1_c;
            dec_rs2 <= rs2_c;
            dec_rs3 <= rs3_c;
            dec_rd <= rd_c;
            dec_csr_funct3 <= csr_funct3_c;
            dec_csr_addr <= csr_addr_c;
            dec_csr_zimm <= csr_zimm_c;
            dec_csr_imm <= csr_imm_c;
        end
    end
endmodule
