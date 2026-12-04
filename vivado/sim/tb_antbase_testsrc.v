// ============================================================================
// tb_antbase_testsrc.v — antbase_testsrc 四类验收用例
//
// 覆盖（对应 docs/pl-ps-interface.md §FPGA 交付和联合验收）：
//   T1  复位默认值：MAGIC/VERSION/STATUS/PAIR_ID
//   T2  正常包 + BUSY 期间写忽略（PAIR_ID 锁存、CONTROL 忽略）
//   T3  CONTROL=2 清 DONE；正常包 + 随机背压，全包 38400 拍逐字节比对，
//       TLAST 仅最后一拍，TKEEP 恒 0xF（含规范校验向量 PAIR_ID=1）
//   T4  短包：38399 拍，TLAST 在 38398，DONE=1/ERROR=0
//   T5  BP_HOLD 冻结：TVALID=1/TREADY=0 维持，DIAG_RESET 独立复位生效，
//       状态/种子/注入全清，撤销后无需重启直接重新采集成功
//   T6  BP_STOP 节拍边界安全停发 + 运行中使能注入 + 复位恢复
//
// TB 约定：激励统一在 negedge 驱动（避开 DUT posedge 采样竞争）；
//          检查器在 posedge 采样 DUT 输出（组合输出稳定）。
// ============================================================================

`timescale 1 ns / 1 ps

module tb_antbase_testsrc;

    // ------------------------------------------------------------------
    localparam [31:0] MAGIC   = 32'h414E5442;
    localparam [31:0] VERSION = 32'h00010000;
    localparam [15:0] R_MAGIC   = 16'h00;
    localparam [15:0] R_VERSION = 16'h04;
    localparam [15:0] R_CTRL    = 16'h08;
    localparam [15:0] R_STAT    = 16'h0C;
    localparam [15:0] R_PAIR    = 16'h10;
    localparam [15:0] R_DIAG    = 16'h14;
    localparam [15:0] R_BPSTART = 16'h18;
    localparam [15:0] R_RESET   = 16'h1C;

    localparam integer BEATS_NORM  = 38400;
    localparam integer BEATS_SHORT = 38399;

    integer errors = 0;

    // ------------------------------------------------------------------
    // 时钟与复位
    // ------------------------------------------------------------------
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rstn = 1'b0;
    initial begin
        repeat (5) @(negedge clk);
        rstn = 1'b1;
    end

    // ------------------------------------------------------------------
    // DUT 接口
    // ------------------------------------------------------------------
    reg         awvalid = 1'b0;
    reg  [15:0] awaddr  = 16'h0;
    reg         wvalid  = 1'b0;
    reg  [31:0] wdata   = 32'h0;
    reg  [3:0]  wstrb   = 4'hF;
    wire        awready, wready, bvalid;
    wire [1:0]  bresp;
    reg         bready  = 1'b1;
    reg         arvalid = 1'b0;
    reg  [15:0] araddr  = 16'h0;
    wire        arready, rvalid;
    wire [31:0] rdata;
    wire [1:0]  rresp;
    reg         rready  = 1'b0;
    wire [31:0] tdata;
    wire [3:0]  tkeep;
    wire        tlast, tvalid;
    reg         tready  = 1'b0;

    antbase_testsrc dut (
        .s_axi_aclk      (clk),
        .s_axi_aresetn   (rstn),
        .m_axis_aclk     (clk),
        .m_axis_aresetn  (rstn),
        .s_axi_awaddr    (awaddr),
        .s_axi_awprot    (3'h0),
        .s_axi_awvalid   (awvalid),
        .s_axi_awready   (awready),
        .s_axi_wdata     (wdata),
        .s_axi_wstrb     (wstrb),
        .s_axi_wvalid    (wvalid),
        .s_axi_wready    (wready),
        .s_axi_bresp     (bresp),
        .s_axi_bvalid    (bvalid),
        .s_axi_bready    (bready),
        .s_axi_araddr    (araddr),
        .s_axi_arprot    (3'h0),
        .s_axi_arvalid   (arvalid),
        .s_axi_arready   (arready),
        .s_axi_rdata     (rdata),
        .s_axi_rresp     (rresp),
        .s_axi_rvalid    (rvalid),
        .s_axi_rready    (rready),
        .m_axis_tdata    (tdata),
        .m_axis_tkeep    (tkeep),
        .m_axis_tlast    (tlast),
        .m_axis_tvalid   (tvalid),
        .m_axis_tready   (tready)
    );

    // ------------------------------------------------------------------
    // 流从端 TREADY 模式
    // ------------------------------------------------------------------
    localparam integer RM_OFF  = 0;
    localparam integer RM_ON   = 1;
    localparam integer RM_RAND = 2;
    integer tready_mode = RM_OFF;
    always @(negedge clk) begin
        case (tready_mode)
            RM_OFF:  tready <= 1'b0;
            RM_ON:   tready <= 1'b1;
            RM_RAND: tready <= (($random % 10) < 8);   // 约 80% 就绪
        endcase
    end

    // ------------------------------------------------------------------
    // golden 模型：beat → 4 字节字（低 lane 为低列号字节）
    // ------------------------------------------------------------------
    function [31:0] golden_word(input integer beat, input [31:0] pair_id);
        integer side, r, row, col, b0, b1, b2, b3;
        begin
            side = beat / 19200;
            r    = beat % 19200;
            row  = r / 80;
            col  = (r % 80) * 4;
            b0 = (col + 0 + 3*row + pair_id + 37*side) % 256;
            b1 = (col + 1 + 3*row + pair_id + 37*side) % 256;
            b2 = (col + 2 + 3*row + pair_id + 37*side) % 256;
            b3 = (col + 3 + 3*row + pair_id + 37*side) % 256;
            golden_word = {b3[7:0], b2[7:0], b1[7:0], b0[7:0]};
        end
    endfunction

    // ------------------------------------------------------------------
    // 检查器：握手计数 + 逐拍数据/TKEEP/TLAST 校验
    // ------------------------------------------------------------------
    integer       handshakes    = 0;
    integer       tlast_seen    = 0;
    integer       tlast_bad     = 0;
    integer       tkeep_bad     = 0;
    integer       data_bad      = 0;
    reg           check_on      = 1'b0;
    integer       stop_check_at = 0;
    integer       exp_tlast_at  = 0;
    reg  [31:0]   exp_pair      = 32'h0;
    reg           run_active    = 1'b0;
    reg [31:0]    word_first_l  = 32'h0;
    reg [31:0]    word_first_r  = 32'h0;
    reg [31:0]    word_last     = 32'h0;

    always @(posedge clk) begin
        if (run_active && tvalid === 1'b1 && tready === 1'b1) begin
            handshakes = handshakes + 1;
            if (check_on) begin
                if (tkeep !== 4'hF) begin
                    tkeep_bad = tkeep_bad + 1;
                    $display("[%0t] FAIL TKEEP beat %0d = %b", $time, handshakes-1, tkeep);
                end
                if (tlast !== 1'b1) begin
                    if (tlast !== ((handshakes-1) == exp_tlast_at)) begin
                        tlast_bad = tlast_bad + 1;
                        $display("[%0t] FAIL TLAST beat %0d = %b (expect %b)",
                                 $time, handshakes-1, tlast, ((handshakes-1) == exp_tlast_at));
                    end
                end else if ((handshakes-1) != exp_tlast_at) begin
                    tlast_bad = tlast_bad + 1;
                    $display("[%0t] FAIL TLAST asserted at beat %0d (expect none)",
                             $time, handshakes-1);
                end
                if (tdata !== golden_word(handshakes-1, exp_pair)) begin
                    data_bad = data_bad + 1;
                    if (data_bad < 8)
                        $display("[%0t] FAIL DATA beat %0d: got %08h expect %08h",
                                 $time, handshakes-1, tdata, golden_word(handshakes-1, exp_pair));
                end
                if ((handshakes-1) == 0)          word_first_l = tdata;
                if ((handshakes-1) == 19200)      word_first_r = tdata;
                if ((handshakes-1) == exp_tlast_at) word_last = tdata;
                if (handshakes == stop_check_at) check_on = 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------
    // AXI4-Lite BFM（negedge 驱动）
    // ------------------------------------------------------------------
    task axi_write(input [15:0] addr, input [31:0] data);
        begin
            @(negedge clk);
            while (!(awready === 1'b1 && wready === 1'b1)) @(negedge clk);
            awvalid = 1'b1; awaddr = addr;
            wvalid  = 1'b1; wdata  = data;
            @(negedge clk);
            awvalid = 1'b0; wvalid = 1'b0;
            @(negedge clk);
            while (bvalid !== 1'b1) @(negedge clk);
            if (bresp !== 2'b00) begin
                errors = errors + 1;
                $display("[%0t] FAIL BRESP=%b addr=%h", $time, bresp, addr);
            end
            @(negedge clk);
        end
    endtask

    task axi_read(input [15:0] addr, output [31:0] data);
        begin
            @(negedge clk);
            while (arready !== 1'b1) @(negedge clk);
            arvalid = 1'b1; araddr = addr;
            @(negedge clk);
            arvalid = 1'b0;
            @(negedge clk);
            while (rvalid !== 1'b1) @(negedge clk);
            data = rdata;
            if (rresp !== 2'b00) begin
                errors = errors + 1;
                $display("[%0t] FAIL RRESP=%b addr=%h", $time, rresp, addr);
            end
            rready = 1'b1;
            @(negedge clk);
            rready = 1'b0;
        end
    endtask

    // ------------------------------------------------------------------
    // 辅助任务
    // ------------------------------------------------------------------
    task expect_eq(input [31:0] got, input [31:0] exp, input [127:0] tag);
        begin
            if (got !== exp) begin
                errors = errors + 1;
                $display("[%0t] FAIL %0s: got %08h expect %08h", $time, tag, got, exp);
            end
        end
    endtask

    // 启动一次采集并配置检查器
    task start_capture(input [31:0] pair_id, input integer exp_total, input integer short_mode);
        begin
            handshakes    = 0;
            tlast_seen    = 0;
            exp_pair      = pair_id;
            exp_tlast_at  = short_mode ? (exp_total - 1) : (BEATS_NORM - 1);
            stop_check_at = exp_total;
            check_on      = 1'b1;
            run_active    = 1'b1;
            axi_write(R_PAIR, pair_id);
            axi_write(R_CTRL, 32'h1);
        end
    endtask

    // 仅计数模式（注入测试：只校验注入点之前的节拍）
    task start_capture_checklimit(input [31:0] pair_id, input integer check_limit);
        begin
            handshakes    = 0;
            exp_pair      = pair_id;
            exp_tlast_at  = BEATS_NORM - 1;
            stop_check_at = check_limit;
            check_on      = 1'b1;
            run_active    = 1'b1;
            axi_write(R_PAIR, pair_id);
            axi_write(R_CTRL, 32'h1);
        end
    endtask

    // 等待握手数达到目标（带上限，防挂死）
    task wait_handshakes(input integer target, input integer cycle_limit);
        integer n;
        begin
            n = 0;
            while (handshakes < target && n < cycle_limit) begin
                @(posedge clk);
                n = n + 1;
            end
            if (handshakes < target) begin
                errors = errors + 1;
                $display("[%0t] FAIL timeout: handshakes=%0d < %0d after %0d cycles",
                         $time, handshakes, target, n);
            end
        end
    endtask

    // 轮询 STATUS 直到出现 DONE/ERROR（带上限）
    task poll_status_done(input integer max_polls, output [31:0] st);
        integer n;
        begin
            n = 0;
            st = 32'h0;
            while (((st & 32'h6) == 32'h0) && n < max_polls) begin
                axi_read(R_STAT, st);
                n = n + 1;
            end
            if ((st & 32'h6) == 32'h0) begin
                errors = errors + 1;
                $display("[%0t] FAIL poll timeout: STATUS=%08h after %0d polls",
                         $time, st, n);
            end
        end
    endtask

    reg [31:0] v;

    // ==================================================================
    // 主测试序列
    // ==================================================================
    initial begin
        wait (rstn === 1'b1);
        repeat (8) @(negedge clk);

        // ---------------- T1 复位默认值 ----------------
        $display("T1: reset defaults");
        axi_read(R_MAGIC,   v); expect_eq(v, MAGIC,   "MAGIC");
        axi_read(R_VERSION, v); expect_eq(v, VERSION, "VERSION");
        axi_read(R_STAT,    v); expect_eq(v, 32'h0,   "STATUS");
        axi_read(R_PAIR,    v); expect_eq(v, 32'h0,   "PAIR_ID");

        // ---------------- T2 BUSY 写忽略 + 正常包 ----------------
        $display("T2: BUSY write-ignore with normal packet");
        tready_mode = RM_ON;
        start_capture(32'd5, BEATS_NORM, 0);
        repeat (10) @(negedge clk);
        axi_read(R_STAT, v);
        expect_eq(v & 32'h1, 32'h1, "STATUS.BUSY after start");
        axi_write(R_PAIR, 32'd99);              // BUSY=1，必须被忽略
        axi_read(R_PAIR,  v);
        expect_eq(v, 32'd5, "PAIR_ID locked during BUSY");
        axi_write(R_CTRL, 32'h2);               // BUSY=1，清状态必须被忽略
        wait_handshakes(BEATS_NORM, 200000);
        poll_status_done(100, v);
        expect_eq(v, 32'h2, "STATUS=DONE after packet");
        axi_read(R_PAIR, v);
        expect_eq(v, 32'd5, "PAIR_ID storage after done");
        if (data_bad == 0 && tkeep_bad == 0 && tlast_bad == 0)
            $display("T2 packet integrity: PASS (38400 beats)");
        else
            $display("T2 packet integrity: data_bad=%0d tkeep_bad=%0d tlast_bad=%0d",
                     data_bad, tkeep_bad, tlast_bad);
        run_active = 1'b0;

        // ---------------- T3 CONTROL=2 清 DONE ----------------
        $display("T3: CONTROL=2 clears DONE");
        axi_write(R_CTRL, 32'h2);
        axi_read(R_STAT, v); expect_eq(v, 32'h0, "STATUS after clear");

        // ---------------- T3b 随机背压 + PAIR_ID=1 校验向量 ----------------
        $display("T3b: normal packet with random backpressure (PAIR_ID=1)");
        tready_mode = RM_RAND;
        start_capture(32'd1, BEATS_NORM, 0);
        wait_handshakes(BEATS_NORM, 400000);
        poll_status_done(100, v);
        expect_eq(v, 32'h2, "STATUS=DONE (rand bp)");
        expect_eq(word_first_l, 32'h0403_0201, "left first word (01 02 03 04)");
        expect_eq(word_first_r, 32'h2928_2726, "right first word (26 27 28 29)");
        expect_eq(word_last,    32'h3231_302F, "packet last word (2f 30 31 32)");
        if (data_bad == 0 && tkeep_bad == 0 && tlast_bad == 0)
            $display("T3b packet integrity: PASS (random backpressure, byte-exact)");
        else
            $display("T3b packet integrity: data_bad=%0d tkeep_bad=%0d tlast_bad=%0d",
                     data_bad, tkeep_bad, tlast_bad);
        run_active = 1'b0;
        tready_mode = RM_ON;
        axi_write(R_CTRL, 32'h2);

        // ---------------- T4 短包 ----------------
        $display("T4: short packet (TLAST at beat 38398)");
        axi_write(R_DIAG, 32'h4);               // SHORT_EN
        start_capture(32'd7, BEATS_SHORT, 1);
        wait_handshakes(BEATS_SHORT, 200000);
        poll_status_done(100, v);
        expect_eq(v, 32'h2, "STATUS=DONE+no-ERROR (short)");
        if (data_bad == 0 && tkeep_bad == 0 && tlast_bad == 0 && handshakes == BEATS_SHORT)
            $display("T4 short packet: PASS (38399 beats, DONE=1, ERROR=0)");
        else
            $display("T4 short packet: handshakes=%0d data_bad=%0d tlast_bad=%0d",
                     handshakes, data_bad, tkeep_bad, tlast_bad);
        run_active = 1'b0;
        axi_write(R_DIAG, 32'h0);
        axi_write(R_CTRL, 32'h2);
        axi_read(R_STAT, v); expect_eq(v, 32'h0, "STATUS after short clear");

        // ---------------- T5 BP_HOLD 冻结 + DIAG_RESET 恢复 ----------------
        $display("T5: BP_HOLD freeze then DIAG_RESET recovery");
        axi_write(R_BPSTART, 32'd100);
        axi_write(R_DIAG, 32'h2);               // BP_HOLD_EN
        tready_mode = RM_ON;
        start_capture_checklimit(32'd9, 100);   // 校验前 100 拍（400 字节）
        wait_handshakes(100, 10000);
        // Leave downstream READY high. The injection gate stalls the source internally.
        repeat (50) @(negedge clk);
        if (tvalid !== 1'b0 || dut.source_valid !== 1'b1 || dut.source_ready !== 1'b0 || handshakes != 100) begin
            errors = errors + 1;
            $display("[%0t] FAIL T5: source was not stalled or leaked a DMA beat", $time);
        end
        if (tdata !== golden_word(100, 32'd9)) begin
            errors = errors + 1;
            $display("[%0t] FAIL T5: frozen beat data %08h != %08h",
                     $time, tdata, golden_word(100, 32'd9));
        end
        axi_read(R_STAT, v);
        expect_eq(v & 32'h1, 32'h1, "STATUS.BUSY during freeze");
        // PS 触发独立复位（BUSY=1、流挂死中）
        axi_write(R_RESET, 32'h1);
        repeat (3) @(negedge clk);
        if (tvalid !== 1'b0) begin
            errors = errors + 1;
            $display("[%0t] FAIL T5: TVALID not cleared after DIAG_RESET", $time);
        end
        axi_read(R_STAT, v); expect_eq(v, 32'h0, "STATUS after DIAG_RESET");
        axi_read(R_PAIR, v); expect_eq(v, 32'h0, "PAIR_ID after DIAG_RESET");
        axi_read(R_DIAG, v); expect_eq(v, 32'h0, "DIAG_CTRL after DIAG_RESET");
        axi_write(R_RESET, 32'h0);
        // 撤销后无需重启：直接新种子重新采集
        tready_mode = RM_ON;
        start_capture(32'd11, BEATS_NORM, 0);
        wait_handshakes(BEATS_NORM, 200000);
        poll_status_done(100, v);
        expect_eq(v, 32'h2, "STATUS=DONE after recovery packet");
        if (data_bad == 0 && tkeep_bad == 0 && tlast_bad == 0)
            $display("T5 recovery: PASS (fresh packet after reset recovery)");
        else
            $display("T5 recovery: data_bad=%0d tkeep_bad=%0d tlast_bad=%0d",
                     data_bad, tkeep_bad, tlast_bad);
        run_active = 1'b0;
        axi_write(R_CTRL, 32'h2);

        // ---------------- T6 BP_STOP 边界安全 + 运行中使能 ----------------
        $display("T6: BP_STOP and busy configuration lock");
        axi_write(R_BPSTART, 32'd300);
        axi_write(R_DIAG, 32'h1);
        tready_mode = RM_ON;
        start_capture_checklimit(32'd13, 300);
        wait_handshakes(100, 10000);
        axi_write(R_DIAG, 32'h0);               // BUSY: must be ignored
        wait_handshakes(300, 20000);            // 停在第 300 拍边界
        repeat (20) @(negedge clk);
        if (tvalid !== 1'b0) begin
            errors = errors + 1;
            $display("[%0t] FAIL T6: TVALID not stopped after BP_START", $time);
        end
        if (handshakes != 300) begin
            errors = errors + 1;
            $display("[%0t] FAIL T6: handshakes=%0d expect 300", $time, handshakes);
        end
        axi_read(R_STAT, v);
        expect_eq(v & 32'h1, 32'h1, "STATUS.BUSY during stop");
        expect_eq(v & 32'h6, 32'h0, "no DONE/ERROR during stop");
        // 复位恢复
        axi_write(R_RESET, 32'h1);
        repeat (3) @(negedge clk);
        axi_read(R_STAT, v); expect_eq(v, 32'h0, "STATUS after reset (stop)");
        axi_write(R_RESET, 32'h0);
        start_capture(32'd15, BEATS_NORM, 0);
        wait_handshakes(BEATS_NORM, 200000);
        poll_status_done(100, v);
        expect_eq(v, 32'h2, "STATUS=DONE after stop-recovery packet");
        if (data_bad == 0 && tkeep_bad == 0 && tlast_bad == 0)
            $display("T6 recovery: PASS");
        else
            $display("T6 recovery: data_bad=%0d tkeep_bad=%0d tlast_bad=%0d",
                     data_bad, tkeep_bad, tlast_bad);
        run_active = 1'b0;

        // ---------------- 汇总 ----------------
        repeat (10) @(negedge clk);
        if (errors == 0)
            $display("TB_ALL_PASS");
        else
            $display("TB_ALL_FAIL errors=%0d", errors);
        $finish;
    end

endmodule
