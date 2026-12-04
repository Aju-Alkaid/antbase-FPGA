// ============================================================================
// antbase_testsrc.v — Antbase 双目测试图源 + AXI4-Lite 控制（接口 v0.1）
//
// 实现规范：antbase-FPGA-main/docs/pl-ps-interface.md（PL-PS 接口 v0.1，权威）
//
// 数据通路（BD 内连接，见 vivado/scripts/mk_bd.tcl）：
//   PS M_AXI_GP0 -> axi_interconnect -> 本 IP S_AXI（控制/状态/注入）
//   本 IP M_AXIS -> axi_dma S2MM -> S_AXI_HP0 -> DDR
//
// 寄存器（字地址 [4:2]，32 位对齐）：
//   0x00 MAGIC    RO 0x414E5442 ("ANTB")
//   0x04 VERSION  RO 0x00010000
//   0x08 CONTROL  WO  1=启动(BUSY=0 才接受)；2=清 DONE/ERROR(BUSY=0 才接受)
//   0x0C STATUS   RO  bit0 BUSY / bit1 DONE / bit2 ERROR
//   0x10 PAIR_ID  RW  空闲可写；触发时锁存；读：BUSY 期返回锁存值，空闲返回存储值
//   0x14 DIAG_CTRL RW bit0 BP_STOP_EN  bit1 BP_HOLD_EN  bit2 SHORT_EN（hold 优先）
//   0x18 DIAG_BP_START RW 注入起始节拍（0 基，17 位有效）
//   0x1C DIAG_RESET RW bit0=1 保持图像源复位；bit0=0 释放（读恒 0）
//
// 流协议（AXI4-Stream 主，32 位）：
//   一包 = 38400 拍 = 左图 19200 拍 + 右图 19200 拍（每拍 4 像素字节）
//   字节序：像素列 c 的字节占 TDATA[8*c[1:0] +: 8]，首字节在最低 lane
//   有效拍 TKEEP=4'hF；TLAST 仅整包最后一拍（正常 = 第 38400 拍）置位
//   像素：byte = (col + 3*row + PAIR_ID + 37*side) mod 256；左 side=0 右 side=1
//
// 故障注入（PS 可复现，详见交付说明；均在触发前于空闲期配置）：
//   BP_STOP  自第 DIAG_BP_START 拍起撤销 TVALID（不再送新拍）。此前已在途的
//            挂起拍按协议完成握手，不中途撤断言。DMA 收到 start 拍
//            （= start*4 字节）后数据流停止，PS 侧超时。
//   BP_HOLD  自第 DIAG_BP_START 拍起，内部源保持 VALID，注入门撤销 READY；
//            DMA 侧不再接收新拍，直到独立复位。两侧各自遵守握手协议。
//   SHORT_EN TLAST 提前到第 38399 拍（0 基 38398），整包 38399 拍；
//            DONE=1、ERROR=0，DMA 实收 153596 字节，由长度不符判失败。
//   DIAG_RESET bit0 独立复位图像源：即使 BUSY=1、流挂死也立即生效；
//            清挂起拍（TVALID 同拍撤销）/计数器/PAIR_ID/全部注入使能；
//            AXI-Lite 通路不受影响。撤销注入的标准流程 = 置位 DIAG_RESET
//            → 轮询 STATUS=0 → 释放 DIAG_RESET → 重新配置采集。
//
// 时钟：单时钟域。s_axi_aclk 与 m_axis_aclk 在 BD 中接同一 FCLK_CLK0。
// 复位：s_axi_aresetn/m_axis_aresetn（低有效）接 proc_sys_reset peripheral_aresetn；
//       DIAG_RESET 为 PS 可独立触发的同步复位保持。
// ============================================================================

`timescale 1 ns / 1 ps

module antbase_testsrc #(
    parameter [31:0] C_MAGIC   = 32'h414E_5442,  // "ANTB"
    parameter [31:0] C_VERSION = 32'h0001_0000   // 接口 v0.1
)(
    // 全局时钟/复位（BD 内两前缀接同一网络，供接口时钟关联）
    input  wire        s_axi_aclk,
    input  wire        s_axi_aresetn,
    input  wire        m_axis_aclk,
    input  wire        m_axis_aresetn,

    // ---- AXI4-Lite 从端口 ----
    input  wire [15:0] s_axi_awaddr,
    input  wire [2:0]  s_axi_awprot,
    input  wire        s_axi_awvalid,
    output wire        s_axi_awready,
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output wire        s_axi_wready,
    output wire [1:0]  s_axi_bresp,
    output wire        s_axi_bvalid,
    input  wire        s_axi_bready,
    input  wire [15:0] s_axi_araddr,
    input  wire [2:0]  s_axi_arprot,
    input  wire        s_axi_arvalid,
    output wire        s_axi_arready,
    output wire [31:0] s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output wire        s_axi_rvalid,
    input  wire        s_axi_rready,

    // ---- AXI4-Stream 主端口（到 AXI DMA S2MM）----
    output wire [31:0] m_axis_tdata,
    output wire [3:0]  m_axis_tkeep,
    output wire        m_axis_tlast,
    output wire        m_axis_tvalid,
    input  wire        m_axis_tready
);

    // ------------------------------------------------------------------
    // 常量
    // ------------------------------------------------------------------
    localparam [16:0] LAST_BEAT_NORM = 17'd38399;   // 正常包最后一拍（0 基）
    localparam [16:0] LAST_BEAT_SHORT= 17'd38398;   // 短包最后一拍（0 基）
    localparam [7:0]  RIGHT_SIDE_OFF = 8'd37;       // side=1 附加项

    // ------------------------------------------------------------------
    // 寄存器组
    // ------------------------------------------------------------------
    reg        busy_r;
    reg        done_r;
    reg        err_r;
    reg [31:0] pair_reg;      // 空闲期 PS 写入的种子
    reg [31:0] pair_lock;     // 触发时锁存
    reg        diag_bp_stop;
    reg        diag_bp_hold;
    reg        diag_short;
    reg [16:0] diag_bp_start;
    reg        reset_hold;    // DIAG_RESET bit0
    reg        tvalid_reg;    // 流输出挂起拍标志

    // ------------------------------------------------------------------
    // 图像源状态（单时钟域）
    // ------------------------------------------------------------------
    reg [16:0] beat_idx;      // 当前节拍号（0 基）
    reg [7:0]  row;           // 0..239
    reg [9:0]  col4;          // 0,4,...,316（列号 = col4 + 拍内偏移）
    reg [7:0]  row_acc;       // 3*row mod 256
    reg [1:0]  side;          // 0=左 1=右
    reg [7:0]  side_base;     // (PAIR_ID[7:0] + 37*side) mod 256

    // ------------------------------------------------------------------
    // AXI4-Lite 写通道（无序到达，双缓冲 1 深）
    // ------------------------------------------------------------------
    reg        aw_full;
    reg [15:0] aw_addr_r;
    reg        w_full;
    reg [31:0] w_data_r;
    reg        b_valid_r;

    assign s_axi_awready = ~aw_full;
    assign s_axi_wready  = ~w_full;
    assign s_axi_bresp   = 2'b00;
    assign s_axi_bvalid  = b_valid_r;

    wire        aw_hand = s_axi_awvalid && s_axi_awready;
    wire        w_hand  = s_axi_wvalid  && s_axi_wready;
    wire        w_exec  = aw_full && w_full && !b_valid_r;  // 两通道齐备且 B 空闲
    wire [15:0] w_addr  = aw_addr_r;
    wire [31:0] w_word  = w_data_r;
    reg [3:0] w_strb_r;
    wire [31:0] w_mask = {{8{w_strb_r[3]}}, {8{w_strb_r[2]}}, {8{w_strb_r[1]}}, {8{w_strb_r[0]}}};
    wire [31:0] pair_merged = (pair_reg & ~w_mask) | (w_word & w_mask);
    wire [31:0] bp_merged = ({15'd0, diag_bp_start} & ~w_mask) | (w_word & w_mask);

    // ------------------------------------------------------------------
    // AXI4-Lite 读通道
    // ------------------------------------------------------------------
    reg        ar_full;      // 地址缓冲占用
    reg [15:0] ar_addr_r;    // 地址缓冲
    reg        r_valid_r;    // 读数据阶段有效

    assign s_axi_arready = ~ar_full;
    assign s_axi_rresp   = 2'b00;
    assign s_axi_rvalid  = r_valid_r;

    wire ar_hand = s_axi_arvalid && s_axi_arready;
    wire r_hand  = r_valid_r && s_axi_rready;

    // ------------------------------------------------------------------
    // 读数据多路器（用读数据阶段锁存的地址）
    // ------------------------------------------------------------------
    reg [31:0] rdata_hold;
    reg [31:0] rdata_mux;
    always @* begin
        case ({(ar_addr_r[15:5] != 0 || ar_addr_r[1:0] != 0), ar_addr_r[4:2]})
            3'd0: rdata_mux = C_MAGIC;
            3'd1: rdata_mux = C_VERSION;
            3'd2: rdata_mux = 32'h0000_0000;                       // CONTROL WO
            3'd3: rdata_mux = {29'h0, err_r, done_r, busy_r};      // STATUS
            3'd4: rdata_mux = busy_r ? pair_lock : pair_reg;       // PAIR_ID
            3'd5: rdata_mux = {29'h0, diag_short, diag_bp_hold, diag_bp_stop};
            3'd6: rdata_mux = {15'h0, diag_bp_start};
            3'd7: rdata_mux = 32'h0000_0000;                       // DIAG_RESET WO
            default: rdata_mux = 32'h0000_0000;
        endcase
    end
    assign s_axi_rdata = rdata_hold;

    // ------------------------------------------------------------------
    // 注入判定与流控制
    // ------------------------------------------------------------------
    // 当前节拍是否处于注入区
    wire bp_engage_cur  = (diag_bp_stop || diag_bp_hold) && (beat_idx  >= diag_bp_start);
    // 下一节拍是否处于注入区（在当前拍握手沿决定新拍是否提供）
    wire bp_engage_next = (diag_bp_stop || diag_bp_hold) && ((beat_idx + 17'd1) >= diag_bp_start);

    wire offering  = busy_r && !reset_hold;
    (* MARK_DEBUG = "TRUE" *) wire source_valid = tvalid_reg;
    wire inject_hold = diag_bp_hold && bp_engage_cur;
    (* MARK_DEBUG = "TRUE" *) wire source_ready = m_axis_tready && !inject_hold;
    wire beat_done = source_valid && source_ready;
    wire src_last  = (beat_idx == (diag_short ? LAST_BEAT_SHORT : LAST_BEAT_NORM));
    wire finish    = beat_done && !bp_engage_cur && src_last;   // 正常整包完成

    // 拍内 4 字节：col + i + row_acc + side_base（低 8 位即 mod 256）
    wire [9:0] sum0 = {2'h0, col4} + {2'h0, row_acc} + {2'h0, side_base};
    wire [9:0] sum1 = sum0 + 10'd1;
    wire [9:0] sum2 = sum0 + 10'd2;
    wire [9:0] sum3 = sum0 + 10'd3;
    wire [31:0] beat_word = {sum3[7:0], sum2[7:0], sum1[7:0], sum0[7:0]};

    assign m_axis_tvalid = source_valid && !inject_hold && m_axis_aresetn;
    assign m_axis_tdata  = beat_word;                 // 挂起期间自然稳定
    assign m_axis_tkeep  = 4'hF;
    assign m_axis_tlast  = tvalid_reg && !bp_engage_cur && src_last;

    // ------------------------------------------------------------------
    // 主时序：寄存器写、图像源推进、复位保持、流输出
    // ------------------------------------------------------------------
    always @(posedge s_axi_aclk or negedge s_axi_aresetn) begin
        if (!s_axi_aresetn) begin
            busy_r         <= 1'b0;
            done_r         <= 1'b0;
            err_r          <= 1'b0;
            pair_reg       <= 32'h0;
            pair_lock      <= 32'h0;
            diag_bp_stop   <= 1'b0;
            diag_bp_hold   <= 1'b0;
            diag_short     <= 1'b0;
            diag_bp_start  <= 17'h0;
            reset_hold     <= 1'b0;
            tvalid_reg     <= 1'b0;
            beat_idx       <= 17'h0;
            row            <= 8'h0;
            col4           <= 10'h0;
            row_acc        <= 8'h0;
            side           <= 2'h0;
            side_base      <= 8'h0;
        end else begin
            // ---- 寄存器写（任意时刻可响应，含 BUSY=1 时，用于注入与复位）----
            if (w_exec && w_addr[15:5] == 0 && w_addr[1:0] == 0) begin
                case (w_addr[4:2])
                    3'd2: begin // CONTROL
                        if (!busy_r && w_strb_r[0]) begin
                            if ((w_word & w_mask) == 32'h1) begin
                                busy_r    <= 1'b1;
                                done_r    <= 1'b0;
                                err_r     <= 1'b0;
                                pair_lock <= pair_reg;
                                beat_idx  <= 17'h0;
                                row       <= 8'h0;
                                col4      <= 10'h0;
                                row_acc   <= 8'h0;
                                side      <= 2'h0;
                                side_base <= pair_reg[7:0];
                            end else if ((w_word & w_mask) == 32'h2) begin
                                done_r <= 1'b0;
                                err_r  <= 1'b0;
                            end
                        end
                    end
                    3'd4: if (!busy_r) pair_reg <= pair_merged;
                    3'd5: if (!busy_r && w_strb_r[0]) begin
                        diag_bp_stop <= w_word[0];
                        diag_bp_hold <= w_word[1];
                        diag_short   <= w_word[2];
                    end
                    3'd6: if (!busy_r) diag_bp_start <= bp_merged[16:0];
                    3'd7: if (w_strb_r[0]) reset_hold <= w_word[0];
                    default: ;                                      // RO/保留
                endcase
            end

            // ---- PS 独立复位保持：清图像源全部状态（含挂起拍与种子）----
            if (reset_hold) begin
                busy_r         <= 1'b0;
                done_r         <= 1'b0;
                err_r          <= 1'b0;
                pair_reg       <= 32'h0;
                pair_lock      <= 32'h0;
                diag_bp_stop   <= 1'b0;
                diag_bp_hold   <= 1'b0;
                diag_short     <= 1'b0;
                diag_bp_start  <= 17'h0;
                tvalid_reg     <= 1'b0;      // 立即撤销挂起拍
                beat_idx       <= 17'h0;
                row            <= 8'h0;
                col4           <= 10'h0;
                row_acc        <= 8'h0;
                side           <= 2'h0;
                side_base      <= 8'h0;
            end else begin
                // ---- 节拍推进（仅在无注入区拍被真实消费时）----
                if (finish) begin
                    busy_r <= 1'b0;          // 整包完成
                    done_r <= 1'b1;
                end else if (beat_done && !bp_engage_cur) begin
                    beat_idx <= beat_idx + 17'd1;
                    col4     <= col4 + 10'd4;
                    if (col4 == 10'd316) begin           // 行末
                        col4 <= 10'h0;
                        if (row == 8'd239) begin         // 侧末
                            row       <= 8'h0;
                            row_acc   <= 8'h0;
                            side      <= side + 2'd1;
                            side_base <= side_base + RIGHT_SIDE_OFF;
                        end else begin
                            row     <= row + 8'd1;
                            row_acc <= row_acc + 8'd3;
                        end
                    end
                end

                // ---- 流输出 TVALID 管控 ----
                if (!offering) begin
                    tvalid_reg <= 1'b0;                     // 空闲/完成
                end else if (tvalid_reg && !m_axis_tready) begin
                    tvalid_reg <= 1'b1;                     // 挂起拍保持到握手
                end else if (beat_done) begin
                    // 当前拍已消费，决定下一拍是否提供
                    if (diag_bp_hold && bp_engage_next)      tvalid_reg <= 1'b1; // hold：冻结/重复
                    else if (diag_bp_stop && bp_engage_next) tvalid_reg <= 1'b0; // stop：节拍边界撤
                    else if (beat_idx == (diag_short ? LAST_BEAT_SHORT : LAST_BEAT_NORM))
                                                             tvalid_reg <= 1'b0; // 最后一拍已消费
                    else                                     tvalid_reg <= 1'b1; // 正常提供下一拍
                end else begin
                    // tvalid=0：决定是否提供当前 beat_idx
                    if (diag_bp_hold && bp_engage_cur)       tvalid_reg <= 1'b1; // hold：断言冻结拍
                    else if (diag_bp_stop && bp_engage_cur)  tvalid_reg <= 1'b0; // stop：保持停发
                    else                                     tvalid_reg <= 1'b1; // 正常提供
                end
            end
        end
    end

    // ------------------------------------------------------------------
    // AXI4-Lite 写通道时序
    // ------------------------------------------------------------------
    always @(posedge s_axi_aclk or negedge s_axi_aresetn) begin
        if (!s_axi_aresetn) begin
            aw_full   <= 1'b0;
            aw_addr_r <= 16'h0;
            w_full    <= 1'b0;
            w_data_r  <= 32'h0;
            w_strb_r  <= 4'h0;
            b_valid_r <= 1'b0;
        end else begin
            // 地址缓冲（同拍既执行写又来新地址：新地址入缓冲，本次用旧值）
            if (aw_hand) begin
                aw_full   <= 1'b1;
                aw_addr_r <= s_axi_awaddr;
            end else if (w_exec) begin
                aw_full <= 1'b0;
            end
            // 数据缓冲
            if (w_hand) begin
                w_full   <= 1'b1;
                w_data_r <= s_axi_wdata;
                w_strb_r <= s_axi_wstrb;
            end else if (w_exec) begin
                w_full <= 1'b0;
            end
            // 响应
            if (w_exec) begin
                b_valid_r <= 1'b1;
            end else if (b_valid_r && s_axi_bready) begin
                b_valid_r <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------
    // AXI4-Lite 读通道时序（地址进入数据阶段时锁存到 r_addr_out）
    // ------------------------------------------------------------------
    always @(posedge s_axi_aclk or negedge s_axi_aresetn) begin
        if (!s_axi_aresetn) begin
            ar_full    <= 1'b0;
            ar_addr_r  <= 16'h0;
            r_valid_r  <= 1'b0;
            rdata_hold <= 32'h0;
        end else begin
            // 读数据完成
            if (r_valid_r && s_axi_rready) begin
                r_valid_r <= 1'b0;
            end
            // 地址缓冲（写在前：同拍既完成又来新地址时以新地址为准）
            if (ar_hand) begin
                ar_full   <= 1'b1;
                ar_addr_r <= s_axi_araddr;
            end
            // 发起读数据阶段（地址被锁存后缓冲即释放，可继续收新地址）
            if (ar_full && !r_valid_r) begin
                r_valid_r  <= 1'b1;
                ar_full    <= 1'b0;
                rdata_hold <= rdata_mux;
            end
        end
    end

    // 未使用端口避免警告
    wire _unused = &{s_axi_awprot, s_axi_arprot, s_axi_wstrb,
                     m_axis_aclk, m_axis_aresetn, 1'b0};

endmodule
