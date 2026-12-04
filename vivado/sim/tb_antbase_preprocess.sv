`timescale 1ns / 1ps

module preprocess_case #(
    parameter integer W = 320,
    parameter integer H = 240,
    parameter integer R = 2,
    parameter integer MAP_CASE = 0,
    parameter MAP_FILE = ""
) (input wire clk, output logic done = 0);
    logic rst_n = 0;
    logic [23:0] s_rgb = 0;
    logic s_valid = 0, s_sof = 0, s_eol = 0, m_ready = 0;
    wire s_ready, m_valid, m_sof, m_eol, frame_error;
    wire [7:0] m_gray;
    antbase_preprocess #(.WIDTH(W), .HEIGHT(H), .ROW_RADIUS(R), .MAP_FILE(MAP_FILE)) dut (
        .clk(clk), .rst_n(rst_n), .s_rgb(s_rgb), .s_valid(s_valid), .s_ready(s_ready),
        .s_sof(s_sof), .s_eol(s_eol), .m_gray(m_gray), .m_valid(m_valid),
        .m_ready(m_ready), .m_sof(m_sof), .m_eol(m_eol), .frame_error(frame_error)
    );

    function automatic int clip(input int p, hi);
        return p < 0 ? 0 : (p > hi ? hi : p);
    endfunction

    function automatic logic [23:0] rgb_at(input int x, y, seed);
        logic [7:0] r, g, b;
        if (seed == 3)
            return 24'hffffff;
        r = (17*x + 53*y + 12*x*y + 137*seed) ^ (7*y);
        g = (39*x + 81*y + 21*x*y + 67*seed) ^ (2*x);
        b = (89*x + 11*y + 41*x*y + 11*seed) ^ (3*y);
        return {r, g, b};
    endfunction

    function automatic int gray_at(input int x, y, seed);
        logic [23:0] rgb;
        rgb = rgb_at(clip(x, W-1), clip(y, H-1), seed);
        return (4899 * int'(rgb[23:16]) + 9617 * int'(rgb[15:8])
                 + 1868 * int'(rgb[7:0]) + 8192) / 16384;
    endfunction

    function automatic int gaussian_at(input int x, y, seed);
        int value, dy, dx, weight;
        value = 0;
        for (dy = -1; dy <= 1; dy++) begin
            for (dx = -1; dx <= 1; dx++) begin
                weight = dx == 0 && dy == 0 ? 1116 : ((dx == 0 || dy == 0) ? 511 : 234);
                value += weight * gray_at(x + dx, y + dy, seed);
            end
        end
        return (value + 2048) / 4096;
    endfunction

    function automatic int pixel_at(input int x, y, seed);
        int sx, sy, x0, x1, y0, y1, fx, fy, value;
        if (MAP_CASE == 0 || (MAP_CASE == 2 && x == 3 && y == 4))
            return gaussian_at(x, y, seed);
        // Independent oracle for the generated translation ROMs.
        sx = clip(16*x + (MAP_CASE == 1 ? -6 : 5), 16*(W-1));
        sy = clip(16*y + (MAP_CASE == 1 ? 24 : MAP_CASE == 2 ? -20 : 0), 16*(H-1));
        x0 = sx / 16;
        y0 = sy / 16;
        fx = sx % 16;
        fy = sy % 16;
        x1 = clip(x0 + 1, W-1);
        y1 = clip(y0 + 1, H-1);
        value = (16-fy) * (16-fx) * gaussian_at(x0, y0, seed)
                + (16-fy) * fx * gaussian_at(x1, y0, seed)
                + fy * (16-fx) * gaussian_at(x0, y1, seed)
                + fy * fx * gaussian_at(x1, y1, seed);
        return (value + 128) / 256;
    endfunction

    task automatic send_pixel(input int pos, seed, input bit bad_marker = 0);
        @(negedge clk);
        s_rgb = rgb_at(pos % W, pos / W, seed);
        s_valid = 1;
        s_sof = (pos == 0) ^ bad_marker;
        s_eol = (pos % W == W-1) ^ bad_marker;
        do @(posedge clk); while (!s_ready);
    endtask

    bit stalled;
    logic [9:0] held;
    integer stall_cycles = 0;
    always @(posedge clk) begin
        if (!rst_n) begin
            stalled <= 0;
        end else begin
            if (stalled && {m_valid, m_gray, m_sof, m_eol} !== {1'b1, held})
                $fatal(1, "%m output valid/data/markers changed under backpressure");
            stalled <= m_valid && !m_ready;
            if (m_valid && !m_ready) begin
                stall_cycles <= stall_cycles + 1;
                held <= {m_gray, m_sof, m_eol};
            end
        end
    end

    task automatic run_frame(input int seed, input bit bad_marker);
        fork
            begin : drive
                for (int pos = 0; pos < W*H; pos++) begin
                    if ((pos + seed) % 17 == 0) begin
                        @(negedge clk);
                        s_valid = 0;
                    end
                    send_pixel(pos, seed, bad_marker && pos == 0);
                end
                @(negedge clk);
                s_valid = 0;
            end
            begin : check_pixels
                int pos, cycle, expected;
                pos = 0;
                cycle = 0;
                while (pos < W*H) begin
                    @(negedge clk);
                    m_ready = (cycle % 37 >= 11) && (cycle % 7 != 3);
                    cycle++;
                    @(posedge clk);
                    if (m_valid && m_ready) begin
                        expected = pixel_at(pos % W, pos / W, seed);
                        if (m_gray !== expected[7:0] || m_sof !== (pos == 0) ||
                            m_eol !== (pos % W == W-1))
                            $fatal(1, "%m seed=%0d pos=%0d got=%h expected=%h sof=%b eol=%b",
                                   seed, pos, m_gray, expected[7:0], m_sof, m_eol);
                        pos++;
                    end
                end
                @(negedge clk);
                m_ready = 0;
                if (frame_error !== (bad_marker || MAP_CASE == 2))
                    $fatal(1, "%m incorrect frame_error after seed=%0d", seed);
            end
        join
    endtask

    localparam integer WARMUP_ROWS = MAP_CASE == 0 ? 2 : R + 2;
    localparam integer WARMUP_PIXELS = W * (H < WARMUP_ROWS ? H : WARMUP_ROWS);
    initial begin
        repeat (3) @(negedge clk);
        rst_n = 1;
        for (int pos = 0; pos < WARMUP_PIXELS; pos++)
            send_pixel(pos, 9);
        @(negedge clk);
        s_valid = 0;
        wait (m_valid);
        repeat (12) @(negedge clk);
        rst_n = 0;
        repeat (3) @(negedge clk);
        if (m_valid !== 0 || frame_error !== 0)
            $fatal(1, "%m reset did not clear a stalled frame");
        rst_n = 1;
        run_frame(1, 0);
        run_frame(2, 1);
        run_frame(3, 0);
        if (stall_cycles < 9)
            $fatal(1, "%m insufficient backpressure coverage");
        repeat (5) begin
            @(posedge clk);
            if (m_valid !== 0)
                $fatal(1, "%m unexpected extra output");
        end
        $display("PREPROCESS_CASE_PASS W=%0d H=%0d MAP=%0d checked=%0d stalled=%0d",
                 W, H, MAP_CASE, 3*W*H, stall_cycles);
        done = 1;
    end
endmodule

module tb_antbase_preprocess;
    reg clk = 0;
    always #5 clk = ~clk;
    wire [4:0] done;
    preprocess_case default_identity (clk, done[0]);
    preprocess_case #(.W(1), .H(1)) singleton (clk, done[1]);
    preprocess_case #(.W(33), .H(129), .MAP_CASE(1), .MAP_FILE("preprocess_future.mem"))
        mapped_future (clk, done[2]);
    preprocess_case #(.W(7), .H(9), .MAP_CASE(2), .MAP_FILE("preprocess_past.mem"))
        mapped_past_with_bad_entry (clk, done[3]);
    preprocess_case #(.W(5), .H(1), .R(0), .MAP_CASE(3), .MAP_FILE("preprocess_horizontal.mem"))
        mapped_horizontal (clk, done[4]);
    initial begin
        wait (&done);
        $display("PREPROCESS_ALL_PASS");
        $finish;
    end
    initial begin
        #20_000_000;
        $fatal(1, "PREPROCESS_TIMEOUT done=%b", done);
    end
endmodule
